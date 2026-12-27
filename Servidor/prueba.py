"""Pruebas del servidor que no necesitan la IA: python -m unittest prueba (dentro de Servidor/)."""
import http.client, json, threading, unittest
from http.server import ThreadingHTTPServer
import scribo_ia as s


class Pruebas(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        s.Peticion.codigo = "abcd-efgh-jkmn"
        cls.srv = ThreadingHTTPServer(("127.0.0.1", 0), s.Peticion)
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls): cls.srv.shutdown(); cls.srv.server_close()

    def pedir(self, metodo, ruta, cuerpo=None, codigo="abcd-efgh-jkmn"):
        c = http.client.HTTPConnection(*self.srv.server_address, timeout=10)
        c.request(metodo, ruta, cuerpo, {"Authorization": "Bearer " + codigo})
        r = c.getresponse(); d = json.loads(r.read()); c.close()
        return r.status, d

    def test_exige_codigo(self):
        for m, p in (("GET", "/salud"), ("POST", "/preguntar"), ("POST", "/transcribir")):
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
        self.assertEqual(s.limpiar("explicar", "Cuesta 5$ y 6$ más")[0], "Cuesta 5$ y 6$ más")

    def test_todas_las_tareas_tienen_instrucciones_validas(self):
        for t in s.TAREAS.values(): t.format(idioma="español", destino="inglés")


if __name__ == "__main__": unittest.main()
