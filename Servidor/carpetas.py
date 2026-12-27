"""Carpetas de asignaturas que Scribo puede traer al iPad. Solo se leen: nunca se escribe ni se borra nada en ellas.

Al ejecutarlo se abre una ventana para elegirlas.
"""
import hashlib, json, os, re, shutil, subprocess, sys, tempfile, threading, time
from pathlib import Path

CARPETA = Path(os.environ.get("SCRIBO_DATOS", Path(os.environ.get("LOCALAPPDATA", Path.home())) / "ScriboIA"))
WORD, PUNTOS = {".doc", ".docx", ".odt", ".rtf"}, {".ppt", ".pptx", ".odp", ".pps", ".ppsx"}
IMAGEN = {".jpg", ".jpeg", ".png", ".heic"}
TEXTO = {".txt", ".md", ".c", ".h", ".cpp", ".hpp", ".cs", ".java", ".kt", ".py", ".js", ".ts", ".sql", ".r", ".m", ".s", ".asm", ".sh", ".hs", ".pl", ".tex", ".v", ".vhd"}
SOBRAN = {"node_modules", "__pycache__", "venv", "build", "dist", "target", "bin", "obj"}
MAX_ARCHIVOS = 5000
oficina = threading.Lock()


class NoSePuede(Exception): pass


def elegidas():
    try: d = json.loads((CARPETA / "carpetas.json").read_text(encoding="utf-8"))
    except (OSError, ValueError): return []
    return [Path(p) for p in d if isinstance(p, str)] if isinstance(d, list) else []


def guardar(rutas):
    CARPETA.mkdir(parents=True, exist_ok=True)
    tmp = CARPETA / "carpetas.json.tmp"
    tmp.write_text(json.dumps([str(r) for r in rutas], ensure_ascii=False), encoding="utf-8")
    os.replace(tmp, CARPETA / "carpetas.json")


def explorar():
    """Lo que se puede traer, y un índice de identificador a ruta: solo se sirve lo que sale de aquí."""
    salida, indice = [], {}
    for raiz in elegidas():
        archivos, omitidos = [], 0
        for dir_, subs, nombres in os.walk(raiz):
            subs[:] = sorted(s for s in subs if s.lower() not in SOBRAN and not s.startswith((".", "$")) and not os.path.islink(os.path.join(dir_, s)) and not os.path.isjunction(os.path.join(dir_, s)))
            pdfs = {os.path.splitext(n)[0].lower() for n in nombres if n.lower().endswith(".pdf")}
            for n in sorted(nombres):
                base, ext = os.path.splitext(n); ext = ext.lower()
                f = Path(dir_, n)
                if n.startswith(("~$", ".")): continue
                # Si ya hay un PDF con el mismo nombre, el Word sería una copia repetida.
                if ext in WORD | PUNTOS and base.lower() in pdfs: continue
                if ext != ".pdf" and ext not in WORD | PUNTOS | IMAGEN | TEXTO: omitidos += 1; continue
                try:
                    if f.is_symlink(): continue
                    st = f.stat()
                except OSError: continue
                if not st.st_size or (ext in TEXTO and st.st_size > 1 << 20): omitidos += 1; continue
                if len(indice) >= MAX_ARCHIVOS: omitidos += 1; continue
                id_ = hashlib.sha256(str(f).lower().encode()).hexdigest()[:32]
                indice[id_] = f
                archivos.append({"id": id_, "ruta": list(f.relative_to(raiz).parts), "bytes": st.st_size, "version": f"{int(st.st_mtime)}-{st.st_size}",
                                 "ext": "txt" if ext in TEXTO else ext[1:] if ext in IMAGEN else "pdf"})
        salida.append({"nombre": raiz.name or str(raiz), "existe": raiz.is_dir(), "archivos": archivos, "omitidos": omitidos})
    return salida, indice


def preparar(id_, f):
    """Ruta del archivo que se envía. Los de Office se convierten una vez y se guardan aparte."""
    ext = f.suffix.lower()
    if ext in TEXTO:
        b = f.read_bytes()
        try: t = b.decode("utf-8-sig")
        except UnicodeDecodeError: t = b.decode("cp1252", "replace")
        return t.encode()
    if ext not in WORD | PUNTOS: return f
    st, cache = f.stat(), CARPETA / "convertidos"
    destino = cache / f"{id_}-{int(st.st_mtime)}-{st.st_size}.pdf"
    with oficina:
        if destino.is_file(): return destino
        cache.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as t:
            copia, pdf = Path(t, "documento" + ext), Path(t, "salida.pdf")
            shutil.copyfile(f, copia)
            convertir(copia, pdf, "word" if ext in WORD else "powerpoint")
            with open(pdf, "rb") as p:
                if p.read(5) != b"%PDF-": raise NoSePuede("Office no ha podido convertir este archivo.")
            for viejo in cache.glob(id_ + "-*.pdf"): viejo.unlink(missing_ok=True)
            shutil.move(pdf, destino)
    return destino


def convertir(entrada, salida, tipo, limite=180):
    if sys.platform != "win32": raise NoSePuede("Para los archivos de Office hace falta Windows con Office.")
    with tempfile.TemporaryFile() as registro:
        p = subprocess.Popen(["powershell", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", str(Path(__file__).with_name("convertir.ps1")),
                              "-Entrada", str(entrada), "-Salida", str(salida), "-Tipo", tipo], stdin=subprocess.DEVNULL, stdout=registro, stderr=subprocess.DEVNULL, creationflags=subprocess.CREATE_NO_WINDOW)
        try: p.wait(limite)
        except subprocess.TimeoutExpired:
            p.kill(); p.wait()
            # Office se ha quedado esperando algo: se cierra solo el que abrió este conversor.
            registro.seek(0); m = re.match(rb"\s*(\d+)", registro.read())
            if m: subprocess.run(["taskkill", "/F", "/PID", m[1].decode()], capture_output=True)
            raise NoSePuede("Office ha tardado demasiado con este archivo. Ábrelo y guárdalo como PDF.")
    if p.returncode or not salida.is_file(): raise NoSePuede("Office no ha podido abrir este archivo. Puede tener contraseña: guárdalo como PDF.")


def ventana():
    import tkinter as tk
    from tkinter import filedialog, messagebox
    try:
        import ctypes; ctypes.windll.shcore.SetProcessDpiAwareness(1)
    except Exception: pass
    v = tk.Tk(); v.title("Carpetas de Scribo"); v.geometry("900x480")
    tk.Label(v, text="Carpetas que puedes traer a Scribo desde el iPad.\nScribo solo las lee: aquí no se cambia ni se borra ningún archivo.", justify="left", anchor="w", font=("Segoe UI", 11)).pack(fill="x", padx=16, pady=12)
    abajo = tk.Frame(v); abajo.pack(side="bottom", fill="x", padx=16, pady=12)
    lista = tk.Listbox(v, font=("Segoe UI", 11), selectmode="extended"); lista.pack(fill="both", expand=True, padx=16)
    rutas = elegidas()
    def pintar():
        lista.delete(0, "end")
        for r in rutas: lista.insert("end", str(r))
    def anadir():
        d = filedialog.askdirectory(title="Elige una carpeta de asignaturas", mustexist=True)
        if not d: return
        n = Path(d)
        if n.parent == n or n == Path.home(): return messagebox.showwarning("Scribo", "Esa carpeta es demasiado grande. Elige la de tus asignaturas.")
        if any(n == r or r in n.parents for r in rutas): return messagebox.showinfo("Scribo", "Esa carpeta ya está incluida.")
        rutas[:] = [r for r in rutas if n not in r.parents] + [n]
        guardar(rutas); pintar()
    def quitar():
        for i in reversed(lista.curselection()): del rutas[i]
        guardar(rutas); pintar()
    for t, f in (("Añadir carpeta…", anadir), ("Quitar de la lista", quitar)): tk.Button(abajo, text=t, command=f, font=("Segoe UI", 11), padx=12, pady=4).pack(side="left", padx=(0, 10))
    tk.Button(abajo, text="Listo", command=v.destroy, font=("Segoe UI", 11), padx=20, pady=4).pack(side="right")
    pintar(); v.mainloop()


if __name__ == "__main__": ventana()
