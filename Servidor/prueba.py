"""Pruebas del servidor que no necesitan la IA: python -m unittest prueba (dentro de Servidor/)."""
import hashlib, http.client, io, json, os, tempfile, threading, time, unittest, zipfile
from pathlib import Path
from unittest import mock
from http.server import ThreadingHTTPServer
import carpetas, scribo_ia as s


class Pruebas(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        s.Peticion.codigo = "abcd-efgh-jkmn"
        cls.srv = ThreadingHTTPServer(("127.0.0.1", 0), s.Peticion)
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls): cls.srv.shutdown(); cls.srv.server_close()

    def pedir(self, metodo, ruta, cuerpo=None, codigo="abcd-efgh-jkmn", **extra):
        c = http.client.HTTPConnection(*self.srv.server_address, timeout=10)
        c.request(metodo, ruta, cuerpo, {"Authorization": "Bearer " + codigo, **extra})
        r = c.getresponse(); d = json.loads(r.read()); c.close()
        return r.status, d

    def test_exige_codigo(self):
        for m, p in (("GET", "/salud"), ("POST", "/preguntar"), ("POST", "/transcribir"), ("POST", "/encargar"), ("POST", "/copia"), ("GET", "/copias"), ("GET", "/copia/x"), ("POST", "/cancelar/x"), ("GET", "/carpetas"), ("GET", "/archivo/x")):
            self.assertEqual(self.pedir(m, p, b"{}" if m == "POST" else None, "mal")[0], 401)

    def test_no_expone_ollama(self):
        for m, p in (("GET", "/api/tags"), ("POST", "/api/delete"), ("POST", "/api/pull"), ("GET", "/../codigo.txt")):
            self.assertEqual(self.pedir(m, p, b"{}" if m == "POST" else None)[0], 404)

    def test_peticiones_malas(self):
        for b in (b"no", b"[]", b'{"tarea":"borrar"}', b'{"tarea":"explicar"}', b'{"tarea":"explicar","imagen":"%%%"}'):
            self.assertEqual(self.pedir("POST", "/preguntar", b)[0], 400, b)
        self.assertEqual(self.pedir("GET", "/trabajo/nada")[0], 404)

    def test_limpieza(self):
        self.assertEqual(s.limpiar("codigo", "Aquí va:\n```python\nx = 1\n```")[0:2], ("x = 1", "python"))
        self.assertEqual(s.limpiar("formula", "$$\\frac{1}{2}$$")[0], "\\frac{1}{2}")
        self.assertEqual(s.limpiar("explicar", "Es $x^2 \\cdot \\frac{x^{n+1}}{n+1}$, \\, \\sin(x) y \\sqrt{x + 1}")[0], "Es x² · (x^(n+1))/(n+1), sin(x) y √(x + 1)")
        self.assertEqual(s.limpiar("resumen", "# Ve´rtices\n- 0 \\le g(v) \\leq n, A' \\subseteq A, ∑_{v \\in V} g_{ij}, a \\leftrightarrow b")[0], "# Vértices\n- 0 ≤ g(v) ≤ n, A' ⊆ A, ∑_(v ∈ V) g_ij, a ↔ b")
        self.assertEqual(s.limpiar("explicar", "Cuesta 5$ y 6$ más")[0], "Cuesta 5$ y 6$ más")

    def test_todas_las_tareas_tienen_instrucciones_validas(self):
        for t in s.TAREAS.values(): t.format(idioma="español", destino="inglés")


    # Copias

    def zip(self, clase="library", cuadernos=1):
        b = io.BytesIO()
        with zipfile.ZipFile(b, "w") as z:
            z.writestr("scribo.json", json.dumps({"format": 1, "kind": clase}))
            for i in range(cuadernos): z.writestr(f"library/docs/{i}/document.json", "{}" * 500)
        return b.getvalue()

    def subir(self, b, huella=None): return self.pedir("POST", "/copia", b, **{"X-Huella": huella or hashlib.sha256(b).hexdigest()})

    def test_copia_completa_y_se_recupera_identica(self):
        with tempfile.TemporaryDirectory() as t, mock.patch.object(s, "COPIAS", Path(t) / "c"):
            b = self.zip()
            codigo, d = self.subir(b)
            self.assertEqual((codigo, d["cuadernos"]), (200, 1))
            self.assertEqual([c["nombre"] for c in self.pedir("GET", "/copias")[1]["copias"]], [d["nombre"]])
            c = http.client.HTTPConnection(*self.srv.server_address, timeout=10)
            c.request("GET", "/copia/" + d["nombre"].replace(" ", "%20"), headers={"Authorization": "Bearer abcd-efgh-jkmn"})
            self.assertEqual(c.getresponse().read(), b); c.close()

    def test_copia_mala_no_se_guarda_ni_borra_las_buenas(self):
        with tempfile.TemporaryDirectory() as t, mock.patch.object(s, "COPIAS", Path(t)):
            viejas = [f"Scribo 2020-01-{d:02} 10.00.00.zip" for d in range(1, 29)]
            for n in viejas: (Path(t) / n).write_bytes(b"x")
            (Path(t) / "mis cosas.txt").write_text("no tocar")
            b = self.zip()
            roto = bytearray(b); roto[len(b) // 3] ^= 255
            for datos, huella in ((b, "0" * 64), (b, "x"), (bytes(roto), None), (b"no es un zip", None), (self.zip("document"), None)):
                self.assertIn(self.subir(datos, huella)[0], (400, 422))
            self.assertEqual(self.subir(self.zip(cuadernos=0))[0], 200)
            self.assertTrue(all((Path(t) / n).exists() for n in viejas), "Una copia vacía ha retirado copias buenas")
            self.assertEqual(self.subir(b)[0], 200)
            quedan = os.listdir(t)
            self.assertIn("mis cosas.txt", quedan)
            self.assertIn(viejas[-1], quedan)
            self.assertNotIn(viejas[0], quedan)
            self.assertFalse([n for n in quedan if n.endswith(".parcial")])

    def test_que_copias_se_conservan(self):
        n = [f"Scribo {a}-{m:02}-{d:02} {h}.00.00.zip" for a in (2025, 2026) for m in range(1, 13) for d in (1, 15, 28) for h in ("08", "20")]
        quedan = sorted(set(n) - set(s.sobrantes(n)))
        self.assertEqual(quedan[-3:], sorted(n)[-3:])
        self.assertEqual({q[7:14] for q in quedan}, {f"2026-{m:02}" for m in range(1, 13)})
        self.assertLessEqual(len(quedan), 3 + 14 + 12)
        self.assertEqual(s.sobrantes(n[:3]), [])

    def test_no_sirve_otros_archivos(self):
        for r in ("/copia/..%2Fcodigo.txt", "/copia/codigo.txt", "/copia/Scribo%202020-01-01%2010.00.00.zip%2F..%2Fx"): self.assertEqual(self.pedir("GET", r)[0], 404)

    # Carpetas de asignaturas

    def test_carpetas_solo_lo_elegido_y_sin_tocarlo(self):
        with tempfile.TemporaryDirectory() as t, mock.patch.object(carpetas, "CARPETA", Path(t) / "datos"):
            raiz = Path(t) / "Cálculo"
            for n, b in {"T1.pdf": b"%PDF-1", "PEC/ñ (1).pdf": b"%PDF-2", "PEC/ñ (1).docx": b"repetido", "x.c": "// año".encode("cp1252"), "~$a.docx": b"x", "v.mp4": b"x", ".git/a.pdf": b"%PDF", "vacio.pdf": b""}.items():
                (raiz / n).parent.mkdir(parents=True, exist_ok=True); (raiz / n).write_bytes(b)
            (Path(t) / "secreto.pdf").write_bytes(b"%PDF")
            self.assertEqual(self.pedir("GET", "/carpetas"), (200, {"carpetas": []}))
            carpetas.guardar([raiz])
            antes = {f: f.stat().st_mtime_ns for f in raiz.rglob("*")}
            c = self.pedir("GET", "/carpetas")[1]["carpetas"][0]
            self.assertEqual((c["nombre"], c["omitidos"]), ("Cálculo", 2))
            self.assertEqual({tuple(a["ruta"]): a["ext"] for a in c["archivos"]}, {("T1.pdf",): "pdf", ("PEC", "ñ (1).pdf"): "pdf", ("x.c",): "txt"})
            def bajar(i):
                h = http.client.HTTPConnection(*self.srv.server_address, timeout=10)
                h.request("GET", "/archivo/" + i, headers={"Authorization": "Bearer abcd-efgh-jkmn"}); r = h.getresponse(); b = r.read(); h.close()
                return r.status, b
            ids = {a["ruta"][-1]: a["id"] for a in c["archivos"]}
            self.assertEqual(bajar(ids["ñ (1).pdf"]), (200, b"%PDF-2"))
            self.assertEqual(bajar(ids["x.c"]), (200, "// año".encode()))
            for malo in ("..%2Fsecreto.pdf", "0" * 32, "T1.pdf"): self.assertEqual(bajar(malo)[0], 404)
            self.assertEqual(antes, {f: f.stat().st_mtime_ns for f in raiz.rglob("*")})
            carpetas.guardar([])
            self.pedir("GET", "/carpetas")
            self.assertEqual(bajar(ids["T1.pdf"])[0], 404, "Una carpeta quitada se sigue sirviendo")

    # Encargos

    def test_encargo_se_recoge_despues(self):
        with mock.patch.object(s, "preguntar", lambda p, c: {"texto": "hola " + p["texto"]}):
            id_ = self.pedir("POST", "/encargar", b'{"tarea":"explicar","texto":"x"}')[1]["trabajo"]
            for _ in range(50):
                d = self.pedir("GET", "/trabajo/" + id_)[1]
                if d["estado"] != "en curso": break
                time.sleep(0.05)
            self.assertEqual(d["respuesta"], {"texto": "hola x"})
            self.assertNotIn("cancelado", d)

    def test_encargo_cancelado(self):
        visto = threading.Event()
        def lento(p, cancelado):
            for _ in range(100):
                if cancelado(): visto.set(); raise s.Fallo(499, "Cancelado.")
                time.sleep(0.02)
        with mock.patch.object(s, "preguntar", lento):
            id_ = self.pedir("POST", "/encargar", b"{}")[1]["trabajo"]
            self.pedir("POST", "/cancelar/" + id_, b"{}")
            self.assertTrue(visto.wait(3))

    def test_ejercicio_con_sus_apartados(self):
        d = {"contexto": "Un grafo $K_8$.", "lista": [{"pregunta": "a) Calcula x.", "puntos": 1, "solucion": "7"}, {"pregunta": "Demuestra.", "puntos": 3, "solucion": "Por \\chi."}], "tema": "t", "pagina": 2}
        x = s.ordenar("ejercicio", json.dumps(d), 2.5)[0]
        self.assertEqual(x["enunciado"], "Un grafo K_8.\n\na) (0,62 p.) Calcula x.\n\nb) (1,88 p.) Demuestra.")
        self.assertEqual(x["solucion"], "a) 7\nb) Por χ.")
        d["lista"] = d["lista"][:1]
        self.assertEqual(s.ordenar("ejercicio", json.dumps(d), 2.5)[0]["enunciado"], "Un grafo K_8.\n\nCalcula x.")
        self.assertIn("∀", s.ordenar("comprobar", '{"valido":true,"solucion":"\\forall x"}')[0]["solucion"])
        self.assertFalse(s.ordenar("comprobar", '{"valido":false,"solucion":"x"}')[0]["valido"])
        self.assertRaises(s.Fallo, s.ordenar, "ejercicio", '{"contexto":"x","lista":[]}')

    def test_ejercicio_que_duda_de_su_enunciado_se_descarta(self):
        d = lambda t: json.dumps({"contexto": "x", "lista": [{"pregunta": "¿n?", "puntos": 1, "solucion": t}], "tema": "t", "pagina": 1})
        self.assertRaises(s.Fallo, s.ordenar, "ejercicio", d("Revisión del enunciado: si el total es 156, no existe n."))
        self.assertRaises(s.Fallo, s.ordenar, "ejercicio", d("No sale. Releamos el contexto."))
        self.assertTrue(s.ordenar("ejercicio", d("No existe ningún n entero, luego la ecuación no tiene solución."))[0]["solucion"])

    def test_temario_vacio_es_valido(self):
        self.assertEqual(s.ordenar("temario", '{"lista":[]}'), [])
        self.assertEqual(s.ordenar("temario", '{"lista":[{"tema":"a","contenido":"b","pagina":3},{"tema":"x"}]}'), [{"tema": "a", "contenido": "b", "pagina": 3}])
        self.assertRaises(s.Fallo, s.ordenar, "temario", '{"lista":[{"tema":"a"')

    def test_formato_descarta_lo_incompleto(self):
        f = s.ordenar("formato", '{"minutos":90,"lista":[{"titulo":"1","descripcion":"d","puntos":25,"apartados":4,"tipo":"x"},{"titulo":""},{"titulo":"2","descripcion":"d","puntos":"no"}]}')
        self.assertEqual([(x["titulo"], x["puntos"], x["apartados"], x["minutos"]) for x in f], [("1", 25, 4, 90), ("2", 0, 0, 90)])

    def test_datos_del_modelo_se_comprueban(self):
        t = '{"lista":[{"pregunta":"¿$x^2$?","respuesta":"a","pagina":2},{"pregunta":"","respuesta":"b","pagina":1},"nada",{"pregunta":"c"}]}'
        self.assertEqual(s.ordenar("tarjetas", t), [{"pregunta": "¿x²?", "respuesta": "a", "pagina": 2}])
        self.assertEqual(s.ordenar("calificar", '{"nota":14,"comentario":"bien"}')[0]["nota"], 10)
        for m in ("", "[]", '{"lista":[]}', '{"lista":[{"preg'): self.assertRaises(s.Fallo, s.ordenar, "tarjetas", m)


if __name__ == "__main__": unittest.main()
