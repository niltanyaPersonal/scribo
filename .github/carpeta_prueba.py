"""Carpeta de asignatura inventada para las pruebas de la app."""
import json, struct, zlib
from pathlib import Path

r = Path("/tmp/asignaturas/Grafos y Complejidad ñ")
(r / "PEC").mkdir(parents=True, exist_ok=True)


def pdf(texto):
    c = f"BT /F1 24 Tf 60 700 Td ({texto}) Tj ET".encode()
    o = [b"<</Type/Catalog/Pages 2 0 R>>", b"<</Type/Pages/Kids[3 0 R]/Count 1>>", b"<</Type/Page/Parent 2 0 R/MediaBox[0 0 595 842]/Contents 4 0 R/Resources<</Font<</F1 5 0 R>>>>>>",
         b"<</Length %d>>stream\n%s\nendstream" % (len(c), c), b"<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"]
    b, pos = b"%PDF-1.4\n", []
    for i, x in enumerate(o, 1): pos.append(len(b)); b += b"%d 0 obj" % i + x + b"endobj\n"
    x = len(b)
    return b + b"xref\n0 6\n0000000000 65535 f \n" + b"".join(b"%010d 00000 n \n" % p for p in pos) + b"trailer<</Size 6/Root 1 0 R>>\nstartxref\n%d\n%%%%EOF" % x


def png(w, h):
    t = lambda n, d: struct.pack(">I", len(d)) + n + d + struct.pack(">I", zlib.crc32(n + d))
    return b"\x89PNG\r\n\x1a\n" + t(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + t(b"IDAT", zlib.compress((b"\0" + b"\xc0\xd0\xe0" * w) * h)) + t(b"IEND", b"")


(r / "Módulo 1.pdf").write_bytes(pdf("Grafos eulerianos"))
(r / "PEC" / "PEC1.pdf").write_bytes(pdf("Ejercicio resuelto"))
(r / "PEC" / "foto.png").write_bytes(png(600, 300))
(r / "código.c").write_text("\n".join(f"// línea {i}" for i in range(1, 201)), encoding="cp1252")
(r / "clase.mp4").write_bytes(b"x")
Path("/tmp/scribo-ia/carpetas.json").write_text(json.dumps([str(r)]), encoding="utf-8")
