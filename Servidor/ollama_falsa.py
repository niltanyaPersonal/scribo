"""Imita a Ollama con respuestas fijas, para probar la app y el servidor sin descargar ningún modelo."""
import json, re
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

EXAMEN = {"lista": [{"enunciado": f"Pregunta {i}: deriva x^{i}", "solucion": f"{i}x", "tema": f"Tema {i}", "puntos": 1, "pagina": i} for i in (1, 2)]}
TARJETAS = {"lista": [{"pregunta": "¿Qué es una derivada parcial?", "respuesta": "Derivar respecto a una variable", "pagina": 2}]}


class Falsa(BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def responder(self, *trozos):
        self.send_response(200); self.end_headers()
        for t in trozos: self.wfile.write(json.dumps(t).encode() + b"\n")

    def do_GET(self): self.responder({"models": [{"name": "qwen3.5:9b"}]})

    def do_POST(self):
        p = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        campos = p.get("format", {}).get("properties", {})
        dentro = campos.get("lista", {}).get("items", {}).get("properties", {})
        if "nota" in campos: t = json.dumps({"nota": 7, "comentario": "Bien planteado." if p["messages"][1].get("images") else "Sin foto"})
        elif "minutos" in campos: t = json.dumps({"minutos": 90, "lista": [{"titulo": f"Pregunta {i}", "tipo": "problema", "puntos": v, "apartados": 2, "descripcion": "Parte de un contexto y pide dos apartados.", "temas": "derivadas parciales"} for i, v in ((1, 25), (2, 75))]})
        elif "contexto" in campos: t = json.dumps({"contexto": "Una empresa modela sus costes.\n" + "Dato del contexto que ocupa una línea.\n" * (45 if "Ya hay ejercicios" in p["messages"][1]["content"] else 1),
                                                   "lista": [{"pregunta": f"a) Pregunta {i}", "puntos": 1, "solucion": "mal"} for i in range(campos["lista"]["minItems"])], "tema": "Costes", "pagina": 1})
        elif "valido" in campos: t = json.dumps({"valido": True, "solucion": "a) 2x b) Crece."})
        elif "se ha quedado encallado" in p["messages"][0]["content"]: t = "Con foto: mira el exponente." if p["messages"][1].get("images") else "Sin foto: empieza por derivar."
        elif "contenido" in dentro: t = json.dumps({"lista": [{"tema": f"Tema de la página {n}", "contenido": "Lo que hay que saber.", "pagina": int(n)} for n in re.findall(r"^\[(\d+)\]$", p["messages"][1]["content"], re.M)]})
        elif "enunciado" in dentro: t = json.dumps(EXAMEN)
        elif "pregunta" in dentro: t = json.dumps(TARJETAS)
        elif "apuntes de estudio completos" in p["messages"][0]["content"]: t = "# Límites\n- **Límite**: valor al que se acerca la función.\n# Derivadas\n" + "- Una idea importante que ocupa una línea del resumen.\n" * 90
        else: t = "Está en la página de las parciales [1]."
        m = len(t) // 2
        self.responder({"message": {"content": t[:m]}}, {"message": {"content": t[m:]}, "done": True, "done_reason": "stop"})


if __name__ == "__main__": ThreadingHTTPServer(("127.0.0.1", 11434), Falsa).serve_forever()
