"""Pruebas del servidor que no necesitan la IA: python -m unittest prueba (dentro de Servidor/)."""
import hashlib, http.client, io, json, os, tempfile, threading, time, unittest, zipfile
from pathlib import Path
from unittest import mock
from http.server import ThreadingHTTPServer
import carpetas, examen as x, scribo_ia as s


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

    # Simulacros

    def temas(self, nombres): return [{"tema": n, "contenido": "", "pagina": f"p{i}"} for i, n in enumerate(nombres)]

    def test_los_examenes_seguidos_cubren_toda_la_asignatura(self):
        todo, vistos = self.temas([f"Asunto {i}" for i in range(40)]), set()
        for _ in range(4):
            p = x.repartir(todo, [("", 2)] * 5, vistos)
            claves = {x.clave(t) for z in p for t in z}
            self.assertEqual((len(claves), len(claves & vistos)), (10, 0))
            vistos |= claves
        self.assertEqual(len(vistos), 40)
        self.assertEqual(len(x.repartir(todo, [("", 3)], vistos)[0]), 3)
        self.assertEqual([len(z) for z in x.repartir(self.temas(["Uno"]), [("", 2), ("", 4), ("x", 1)], set())], [1, 1, 1])
        self.assertEqual(x.repartir([], [("", 2)], set()), [[]])

    def test_cada_ejercicio_recibe_la_zona_que_encaja(self):
        t = self.temas(["Combinatoria básica", "Permutaciones", "Coloración de grafos", "Número cromático", "Reducción polinómica", "Clase NP completa"])
        p = x.repartir(t, [("demostrar una reduccion polinómica en NP", 2), ("calcular permutaciones", 2), ("coloración de un mapa", 2)], set())
        self.assertEqual([z[0]["tema"] for z in p], ["Reducción polinómica", "Combinatoria básica", "Coloración de grafos"])

    def test_puntos_y_ejercicios_repetidos(self):
        p = lambda t, v: {"titulo": t, "tipo": "", "puntos": v}
        self.assertEqual(x.puntos([p("1", 25), p("2", 75)]), [2.5, 7.5])
        self.assertEqual(x.puntos([p("1", 3), p("2", 0)]), [5, 5])
        self.assertEqual([y["titulo"] for y in x.juntar([p("Pregunta 1", 1), p("Pregunta 2.", 1), p("2", 1), p("Formato y fecha de entrega", 1)])], ["Pregunta 1", "Pregunta 2."])

    def encargo(self, **k):
        hoja = lambda d, i, t: {"doc": d, "pagina": f"{d}{i}", "texto": t}
        return {"partes": [{"clave": f"{i:024x}", "practica": False, "hojas": [hoja("T", 2 * i, f"tema{i} " * 700), hoja("T", 2 * i + 1, "sigue " * 700)]} for i in range(6)]
                + [{"clave": "f" * 24, "practica": True, "hojas": [hoja("P", 0, "Enunciado de la PEC")]}], "cantidad": 3, "formato": "P", **k}

    def ia(self, malas=()):
        """IA de mentira: apunta lo que se le pide y falla en lo que se le diga."""
        pedidas, comprobadas = [], [0]
        def f(q, *_, **__):
            pedidas.append(q); t = q["tarea"]
            if t == "temario":
                if any(m in q["texto"] and q["texto"].count("\n[") >= n for m, n in malas): raise s.Fallo(502, "no")
                d = [{"tema": "Tema " + q["texto"][4:12], "contenido": "c", "pagina": 1}]
            elif t == "formato": d = [{"titulo": str(i), "tipo": "problema", "puntos": v, "apartados": 2, "descripcion": "d", "temas": "", "minutos": 90} for i, v in ((1, 25.0), (2, 75.0))]
            elif t == "ejercicio": d = [{"contexto": "C", "apartados": [{"pregunta": f"P{len(pedidas)}{i}", "solucion": "borrador", "puntos": 1} for i in range(q["apartados"])], "tema": "t", "pagina": 1}]
            elif t == "comprobar":
                comprobadas[0] += 1
                d = [{"valido": self.vale(comprobadas[0]), "solucion": "buena"}]
            else: d = [{"enunciado": "a", "solucion": "b", "tema": "t", "puntos": 1.0, "pagina": 1}] * q["cantidad"]
            return {"datos": d}
        return f, pedidas

    vale = staticmethod(lambda n: n != 1)
    def hacer(self, p, f, **k): return x.Examen(p, f, s.Fallo, lambda: None, lambda *a: None, lambda: False, **k).hacer()

    def test_simulacro_entero_como_la_pec(self):
        f, pedidas = self.ia()
        r = self.hacer(self.encargo(), f)
        self.assertEqual(sum(q["tarea"] == "temario" for q in pedidas), 7, "Tiene que leer todas las partes, PEC incluida")
        self.assertEqual([q["puntos"] for q in r["preguntas"]], [2.5, 7.5])
        self.assertEqual({q["solucion"] for q in r["preguntas"]}, {"a) buena\nb) buena"})
        self.assertIn("b) (1,25 p.) P", r["preguntas"][0]["enunciado"])
        self.assertEqual([q["apartados"] for q in pedidas if q["tarea"] == "ejercicio"], [2, 1, 2], "Solo se cambia el apartado que no se puede resolver")
        self.assertEqual((r["minutos"], len(r["leido"]), r["aviso"], r["preguntas"][0]["doc"]), (90, 7, "", "T"))
        # La segunda vez no lee nada: ni lo que manda el iPad ni lo que recuerda el PC.
        f, pedidas = self.ia()
        p = self.encargo(estructura=r["estructura"], vistos=r["cubiertos"])
        for i in p["partes"][:3]: i["temas"] = r["leido"][i["clave"]]
        r2 = self.hacer(p, f, leer=r["leido"].get)
        self.assertFalse([q for q in pedidas if q["tarea"] in ("temario", "formato")])
        self.assertEqual(len(set(r["cubiertos"]) | set(r2["cubiertos"])), 6, "Repite temas cuando aún quedan nuevos")

    def test_un_ejercicio_sin_arreglo_no_se_da_por_bueno(self):
        f, pedidas = self.ia()
        with mock.patch.object(Pruebas, "vale", staticmethod(lambda n: False)): self.assertRaises(x.NoSale, self.hacer, self.encargo(), f)
        # Tras tres cambios, el apartado malo se quita y los puntos se reparten entre los demás.
        f, pedidas = self.ia()
        p = self.encargo(estructura=[{"titulo": "1", "tipo": "t", "puntos": 1.0, "apartados": 3, "descripcion": "d", "temas": ""}])
        with mock.patch.object(Pruebas, "vale", staticmethod(lambda n: n in (1, 6))): r = self.hacer(p, f)
        self.assertEqual((r["preguntas"][0]["enunciado"].count("(5 p.)"), r["preguntas"][0]["solucion"]), (2, "a) buena\nb) buena"))

    def test_latex_con_la_barra_sin_doblar(self):
        d = r'{"valido":true,"solucion":"\triangle(G)=3, \bar{G}, \textstyle\bigcup A, m \textgreater 3, \binom{7}{2}\nfin"}'.replace("\\\\", "\\")
        self.assertEqual(s.ordenar("comprobar", d)[0]["solucion"], "Δ(G)=3, G\u0305, ⋃ A, m > 3, C(7, 2)\nfin")
        self.assertFalse(s.ordenar("comprobar", '{"valido":true,"solucion":"Es un árbol. Revisemos: no puede ser."}')[0]["valido"])

    def test_si_se_atasca_lee_por_mitades_y_lo_que_no_lee_lo_dice(self):
        f, _ = self.ia([("tema2", 1)])
        self.assertEqual((lambda r: (len(r["leido"]), r["aviso"]))(self.hacer(self.encargo(), f)), (7, ""))
        f, _ = self.ia([("tema2", 0)])
        r = self.hacer(self.encargo(formato=None), f)
        self.assertEqual((len(r["leido"]), len(r["preguntas"])), (6, 3))
        self.assertIn("una parte", r["aviso"])

    def esperar(self, id_):
        for _ in range(100):
            d = self.pedir("GET", "/examen/" + id_)[1]
            if d["estado"] != "en curso": return d
            time.sleep(0.05)
        self.fail("No termina")

    def test_el_examen_sobrevive_a_un_reinicio_del_pc(self):
        with tempfile.TemporaryDirectory() as t, mock.patch.object(s, "ENCARGOS", Path(t) / "a"), mock.patch.object(s, "LEIDO", Path(t) / "b"), mock.patch.object(s, "ia_lista", lambda: True):
            f, _ = self.ia()
            with mock.patch.object(s, "preguntar", f):
                e, d = self.pedir("POST", "/examen", json.dumps(self.encargo()))
                self.assertEqual(e, 200)
                self.assertEqual(len(self.esperar(d["trabajo"])["examen"]["preguntas"]), 2)
                # Terminado y con la memoria borrada, se sigue pudiendo recoger.
                s.trabajos.clear()
                self.assertEqual(self.esperar(d["trabajo"])["estado"], "listo")
                self.assertFalse(list(s.ENCARGOS.glob("*.pendiente.json")))
                # A medias: al abrir de nuevo sigue solo.
                s.escribir(s.ENCARGOS / ("a" * 32 + ".pendiente.json"), self.encargo())
                self.assertEqual(s.retomar(), 1)
                self.assertEqual(self.esperar("a" * 32)["estado"], "listo")
            self.assertEqual(self.pedir("GET", "/examen/" + "0" * 32)[0], 404)
            self.assertEqual(self.pedir("GET", "/examen/..%2Fcodigo")[0], 404)
            for malo in ({}, {"partes": []}, self.encargo(estructura=[{}]), {"partes": [{"clave": "../x", "practica": False, "hojas": [{"doc": "a", "pagina": "b", "texto": "c"}]}]}):
                self.assertEqual(self.pedir("POST", "/examen", json.dumps(malo))[0], 400)

    def test_parar_un_examen(self):
        with tempfile.TemporaryDirectory() as t, mock.patch.object(s, "ENCARGOS", Path(t) / "a"), mock.patch.object(s, "LEIDO", Path(t) / "b"), mock.patch.object(s, "ia_lista", lambda: True):
            f, pedidas = self.ia()
            def lenta(*a, **k): time.sleep(0.1); return f(*a, **k)
            with mock.patch.object(s, "preguntar", lenta):
                id_ = self.pedir("POST", "/examen", json.dumps(self.encargo()))[1]["trabajo"]
                time.sleep(0.15); self.pedir("POST", "/cancelar/" + id_, b"{}")
                self.assertEqual(self.esperar(id_)["estado"], "error")
            self.assertLess(len(pedidas), 6)
            self.assertFalse(list(s.ENCARGOS.glob("*.json")))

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
