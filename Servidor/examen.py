"""Prepara un simulacro entero en el PC: lee la asignatura, estudia el formato, reparte los temas, redacta y comprueba.

El iPad manda el encargo y puede cerrarse. Lo que hace falta para seguir tras un reinicio se guarda en disco.
"""
import json, math, random, re, unicodedata
from collections import Counter


class Parado(Exception): pass
class NoSale(Exception):
    """Un motivo que se le puede enseñar al estudiante."""


def plegar(s): return "".join(c for c in unicodedata.normalize("NFD", s.casefold()) if not unicodedata.combining(c))


VACIAS = set("para como esta este esto estos estas entre desde hasta sobre cada donde cuando tiene pide unos unas ejercicio problema apartado apartados calcular pregunta preguntas with that this from amb per les dels que los las una del con por sus son mas".split())
def palabras(s): return [w[:7] for w in re.findall(r"\w+", plegar(s)) if len(w) > 2 and w not in VACIAS]


def parecidos(consulta, textos, limite):
    """BM25: posiciones de los textos que más tratan de la consulta y su puntuación, de mejor a peor."""
    busca, docs = set(palabras(consulta)), [Counter(palabras(t)) for t in textos]
    if not busca or not docs: return []
    media = sum(sum(d.values()) for d in docs) / len(docs) or 1
    idf = {w: math.log(1 + (len(docs) - n + 0.5) / (n + 0.5)) for w in busca if (n := sum(w in d for d in docs))}
    nota = lambda d: sum(v * d[w] * 2.2 / (d[w] + 1.2 * (0.25 + 0.75 * sum(d.values()) / media)) for w, v in idf.items() if w in d)
    orden = sorted(((nota(d), i) for i, d in enumerate(docs)), key=lambda x: (-x[0], x[1]))
    return [(i, n) for n, i in orden if n > 0][:limite]


def clave(t): return t["pagina"] + "/" + plegar(t["tema"])
def texto(t): return t["tema"] + ": " + t["contenido"]


def repartir(temas, ejercicios, vistos, azar=random.random):
    """Una zona distinta del temario para cada ejercicio, la que mejor encaje, y dentro de ella temas seguidos.
    Primero los que no se han preguntado nunca. `ejercicios`: pares (de qué va, cuántos temas)."""
    if not temas or not ejercicios: return [[] for _ in ejercicios]
    n, libres = len(ejercicios), [t for t in temas if clave(t) not in vistos]
    faltan = sum(k for _, k in ejercicios) - len(libres)
    if not libres: libres = temas
    elif faltan > 0:
        # Los últimos temas nuevos entran seguro; el resto se completa con repetidos.
        viejos = [i for i, t in enumerate(temas) if clave(t) in vistos]
        extra = set(random.sample(viejos, min(faltan, len(viejos))))
        libres = [t for i, t in enumerate(temas) if i in extra or clave(t) not in vistos]
    zonas = [libres[len(libres) * i // n:len(libres) * (i + 1) // n] or [libres[i % len(libres)]] for i in range(n)]
    pares = [(-nota, e, z) for e, (de, _) in enumerate(ejercicios) for z, nota in parecidos(de, [" ".join(map(texto, z)) for z in zonas], n)]
    suya = {}
    for _, e, z in sorted(pares):
        if e not in suya and z not in suya.values(): suya[e] = z
    quedan = [z for z in range(n) if z not in suya.values()]
    out = []
    for e, (_, k) in enumerate(ejercicios):
        z = zonas[suya[e] if e in suya else quedan.pop(0)]
        k = min(len(z), max(1, k)); i = min(len(z) - k, int(azar() * (len(z) - k + 1)))
        out.append(z[i:i + k])
    return out


def material(hojas, temas, limite):
    """Las páginas donde se explican unos temas y las siguientes, por si la explicación continúa."""
    if sum(len(h["texto"]) for h in hojas) <= limite: return hojas
    suyas = {t["pagina"] for t in temas}
    dentro = {i for i, h in enumerate(hojas) if h["pagina"] in suyas}
    total = sum(len(hojas[i]["texto"]) for i in dentro)
    for i in sorted(dentro):
        j = i + 1
        if j < len(hojas) and j not in dentro and hojas[j]["doc"] == hojas[i]["doc"] and total + len(hojas[j]["texto"]) <= limite:
            dentro.add(j); total += len(hojas[j]["texto"])
    return [hojas[i] for i in sorted(dentro)]


def numerar(hojas, limite):
    """Con sitio limitado, cada página se recorta por igual: ninguna desaparece."""
    cada = max(300, limite // max(1, len(hojas)))
    sobra = limite - sum(min(len(h["texto"]), cada) for h in hojas)
    out = []
    for i, h in enumerate(hojas):
        n = cada
        if len(h["texto"]) > cada and sobra > 0: extra = min(sobra, len(h["texto"]) - cada); n += extra; sobra -= extra
        out.append(f"[{i + 1}]\n{h['texto'][:n]}")
    return "\n\n".join(out)[:limite + 400]


def puntos(partes):
    """10 puntos en la misma proporción que el original; si no los dice todos, a partes iguales."""
    total = sum(p["puntos"] for p in partes)
    if not all(p["puntos"] > 0 for p in partes): return [round(10 / len(partes), 2)] * len(partes)
    return [round(p["puntos"] / total * 10, 2) for p in partes]


def juntar(listas):
    """Un ejercicio partido entre dos trozos del documento puede salir dos veces. Las normas de entrega no son ejercicios."""
    out, vistas = [], set()
    for p in listas:
        if any(x in plegar(p["titulo"] + " " + p["tipo"]) for x in ("instruccion", "administrativ", "entrega")): continue
        t = plegar(p["titulo"]); k = "".join(c for c in t if c.isdigit()) or "".join(c for c in t if c.isalpha())
        if k not in vistas: vistas.add(k); out.append(p)
    return out


def componer(contexto, lista, valor):
    """Enunciado y solución completos, con las letras y los puntos de cada apartado."""
    pesos = [x["puntos"] for x in lista]
    if not all(pesos): pesos = [1] * len(lista)
    letra = lambda i: "" if len(lista) == 1 else f"{chr(97 + i)}) "
    vale = lambda i: f"({round(valor * pesos[i] / sum(pesos), 2):g} p.) ".replace(".", ",", 1).replace("p,)", "p.)") if valor and len(lista) > 1 else ""
    return {"enunciado": "\n\n".join(t for t in [contexto] + [letra(i) + vale(i) + x["pregunta"] for i, x in enumerate(lista)] if t),
            "solucion": "\n".join(letra(i) + x["solucion"] for i, x in enumerate(lista))}


def trozos(hojas, limite):
    out, n = [], 0
    for h in hojas:
        if not out or n + len(h["texto"]) > limite: out.append([]); n = 0
        out[-1].append(h); n += len(h["texto"])
    return out


def validar(p):
    """Forma mínima del encargo; lanza ValueError si no la tiene."""
    s = lambda x: isinstance(x, str)
    ok = isinstance(p, dict) and isinstance(p.get("partes"), list) and p["partes"] and all(
        isinstance(x, dict) and s(x.get("clave")) and re.fullmatch(r"[0-9a-f]{24}", x["clave"]) and isinstance(x.get("practica"), bool)
        and isinstance(x.get("hojas"), list) and x["hojas"] and all(isinstance(h, dict) and all(s(h.get(k)) for k in ("doc", "pagina", "texto")) for h in x["hojas"])
        and (x.get("temas") is None or isinstance(x["temas"], list) and all(isinstance(t, dict) and all(s(t.get(k)) for k in ("tema", "contenido", "pagina")) for t in x["temas"]))
        for x in p["partes"])
    ok = ok and isinstance(p.get("cantidad", 5), int) and all(isinstance(p.get(k) or [], list) for k in ("vistos", "estructura"))
    ok = ok and all(isinstance(e, dict) and all(s(e.get(k)) for k in ("titulo", "tipo", "descripcion", "temas")) and isinstance(e.get("puntos"), (int, float)) and isinstance(e.get("apartados"), int) for e in p.get("estructura") or [])
    if not ok: raise ValueError


class Examen:
    """`preguntar(p)` habla con la IA y lanza `fallo` si no sale; `vivo()` espera a que la IA esté lista; `avisar(texto, progreso)` cuenta cómo va."""
    def __init__(self, p, preguntar, fallo, vivo, avisar, cancelado, leer=lambda k: None, guardar=lambda k, t: None):
        self.p, self.fallo, self.vivo, self.avisar, self.cancelado, self.leer, self.guardar = p, fallo, vivo, avisar, cancelado, leer, guardar
        self.ia, self.idioma, self.deseo = preguntar, p.get("idioma"), str(p.get("deseo") or "")[:300]

    def pedir(self, tarea, **k):
        if self.cancelado(): raise Parado
        try: return self.ia({"tarea": tarea, "idioma": self.idioma, **k})["datos"]
        except self.fallo:
            if self.cancelado(): raise Parado
            # Si la IA está caída no es culpa del texto: se espera a que vuelva.
            self.vivo()
            raise

    def temas_de(self, hojas, nivel=0):
        """Temas de una parte, o None si no hay manera. Si se atasca con ella entera, prueba por mitades."""
        for _ in range(2):
            try: return [{"tema": x["tema"], "contenido": x["contenido"], "pagina": hojas[x["pagina"] - 1 if 0 < x["pagina"] <= len(hojas) else 0]["pagina"]}
                         for x in self.pedir("temario", texto="\n\n".join(f"[{i + 1}]\n{h['texto']}" for i, h in enumerate(hojas)))]
            except self.fallo: pass
        if nivel == 2 or len(hojas) < 2: return None
        m = len(hojas) // 2
        a = self.temas_de(hojas[:m], nivel + 1)
        b = self.temas_de(hojas[m:], nivel + 1) if a is not None else None
        return None if b is None else a + b

    def leer_todo(self):
        partes, leido, sin = self.p["partes"], {}, 0
        for i, x in enumerate(partes):
            t = x.get("temas")
            if t is None: t = self.leer(x["clave"])
            if t is None:
                self.avisar(f"Leyendo la asignatura entera: parte {i + 1} de {len(partes)}", 0.75 * i / len(partes))
                t = self.temas_de(x["hojas"])
                if t is None: sin += 1; continue
                self.guardar(x["clave"], t)
            leido[x["clave"]] = t
        return leido, sin

    def hacer(self):
        leido, sin = self.leer_todo()
        partes, avisos = self.p["partes"], []
        self.hojas = [h for x in partes if not x["practica"] for h in x["hojas"]]
        self.pecs = [h for x in partes if x["practica"] for h in x["hojas"]]
        temas = [t for x in partes if not x["practica"] for t in leido.get(x["clave"], [])]
        self.pedido = [t for x in partes if x["practica"] for t in leido.get(x["clave"], [])]
        if not self.hojas: raise NoSale("Esos cuadernos no tienen texto reconocido todavía.")
        if self.deseo:
            elegidos = {i for i, _ in parecidos(self.deseo, [texto(t) for t in temas], 40)}
            temas = [t for i, t in enumerate(temas) if i in elegidos]
            if not temas: raise NoSale("No encuentro esos temas en los cuadernos elegidos.")
        if not temas: raise NoSale("La IA no ha encontrado temas de los que preguntar en esos cuadernos.")
        self.vistos = set(self.p.get("vistos") or [])
        salida = {"estructura": None, "minutos": 0}
        if self.p.get("formato"): preguntas, plan, faltan = self.como_el_original(temas, salida)
        else: preguntas, plan, faltan = self.libre(temas)
        if not preguntas: raise NoSale("La IA no ha preparado ninguna pregunta. Prueba otra vez.")
        if faltan: avisos.append(f"No se ha podido redactar el ejercicio {', '.join(faltan)} del original. El resto está listo; puedes preparar otro simulacro.")
        if sin: avisos.append(f"La IA no ha podido leer {'una parte' if sin == 1 else f'{sin} partes'} de tus documentos; lo intentará otra vez en el próximo simulacro.")
        return {**salida, "preguntas": preguntas, "cubiertos": sorted({clave(t) for z in plan for t in z}), "leido": leido, "aviso": " ".join(avisos)}

    def encargo(self, temas, hechas):
        ya = ", ".join(q["tema"] for q in hechas if q["tema"])
        return "\n".join(x for x in ("Tiene que evaluar estos temas, aunque el formato original tratara de otros:\n" + "\n".join("- " + texto(t)[:300] for t in temas) if temas else "",
                                     f"Céntrate en: {self.deseo}." if self.deseo else "", f"Ya hay ejercicios sobre: {ya}. Elige otra cosa." if ya else "") if x)

    def muestra(self, hojas, de, limite):
        if not hojas: return ""
        mejores = sorted(i for i, _ in parecidos(de, [h["texto"] for h in hojas], 2)) or [0]
        return "\n\n".join(hojas[i]["texto"][:limite // len(mejores)] for i in mejores)

    def en_las_pecs(self, temas):
        mejores = parecidos(" ".join(map(texto, temas)), [texto(t) for t in self.pedido], 4)
        return "\n\nEn las PEC de la asignatura se ha pedido:\n" + "\n".join("- " + texto(self.pedido[i])[:250] for i, _ in mejores) if mejores else ""

    def estudiar_formato(self, original, salida):
        lista, minutos, ultimo = [], 0, None
        cachos = trozos(original, 11_000)
        for i, c in enumerate(cachos):
            self.avisar("Estudiando el formato del examen" + (f": {i + 1} de {len(cachos)}" if len(cachos) > 1 else ""), 0.76)
            antes = "Este trozo continúa el examen. Ya se han descrito: " + ", ".join(p["titulo"] for p in lista) + "." if lista else ""
            # Una portada o una hoja de respuestas no tiene preguntas: no es un fallo si otras sí.
            try: d = self.pedir("formato", texto="\n\n".join(h["texto"] for h in c), pregunta=antes)
            except self.fallo as e: ultimo = e; continue
            for x in d:
                minutos = max(minutos, x.get("minutos") or 0)
                if x.get("titulo") and x.get("descripcion"):
                    lista.append({"titulo": x["titulo"], "tipo": x.get("tipo") or "", "puntos": x.get("puntos") or 0, "apartados": x.get("apartados") or 0, "descripcion": x["descripcion"], "temas": x.get("temas") or ""})
        lista = juntar(lista)[:12]
        if not lista: raise ultimo or NoSale("No encuentro las preguntas en ese documento.")
        salida.update(estructura=lista, minutos=minutos if 10 <= minutos <= 300 else 0)
        return lista

    def como_el_original(self, temas, salida):
        original = [h for h in self.pecs if h["doc"] == self.p["formato"]]
        partes = self.p.get("estructura") or []
        if not partes:
            if not original: raise NoSale("El examen de modelo no tiene texto reconocido todavía.")
            partes = self.estudiar_formato(original, salida)
        valen = puntos(partes)
        de = [f"{x['tipo']} {x['temas']} {x['descripcion']}" for x in partes]
        plan = repartir(temas, [(d, max(2, min(4, x["apartados"]))) for d, x in zip(de, partes)], self.vistos)
        hechas, faltan = [], []
        for i, x in enumerate(partes):
            avance = 0.78 + 0.21 * i / len(partes)
            hojas = material(self.hojas, plan[i], 9_000)
            decir = lambda v: f"{v:g}".replace(".", ",")
            formato = (f"Tipo: {x['tipo']}. Apartados: {x['apartados'] or 'ninguno'}. Vale {decir(valen[i])} puntos sobre 10"
                       + (f"; en el original, {decir(x['puntos'])}: conserva la proporción entre apartados" if x["puntos"] > 0 else "") + ".\n" + x["descripcion"])
            encargo, muestra = self.encargo(plan[i], hechas), self.muestra(original, de[i], 2_600) + self.en_las_pecs(plan[i])
            hecha = None
            for intento in range(3):
                self.avisar(f"{'Rehaciendo' if intento else 'Redactando'} el ejercicio {i + 1} de {len(partes)}", avance)
                try: q = self.pedir("ejercicio", texto=numerar(hojas, 9_000), pregunta=encargo, modelo=muestra, formato=formato, apartados=x["apartados"], valor=valen[i])[0]
                except (self.fallo, IndexError): continue
                buenos = self.comprobar(q, hojas, lambda j: self.avisar(f"Comprobando el ejercicio {i + 1} de {len(partes)}: apartado {j + 1} de {len(q['apartados'])}", avance + 0.2 / len(partes) * (j + 1) / (len(q["apartados"]) + 1)))
                # Con la mitad de los apartados mal, el problema es el enunciado común.
                if len(buenos) * 2 > len(q["apartados"]) or len(buenos) == 1 == len(q["apartados"]):
                    hecha = self.pregunta({**q, **componer(q["contexto"], buenos, valen[i]), "puntos": valen[i]}, hojas)
                    break
            if hecha: hechas.append(hecha)
            else: faltan.append(str(i + 1))
        return hechas, plan, faltan

    def comprobar(self, q, hojas, avisar):
        """Resuelve cada apartado a ciegas, sin ver la solución de quien lo inventó, que arrastraría sus errores.
        El que no se puede resolver se cambia por otro; si tampoco sale, se quita. Devuelve los buenos."""
        buenos, cambios = [], 0
        for j, a in enumerate(q["apartados"]):
            avisar(j)
            while a:
                antes = "\n\n".join(f"{chr(97 + k)}) {b['pregunta']}\nSolución: {b['solucion'][:600]}" for k, b in enumerate(buenos))
                t = f"Enunciado común:\n{q['contexto']}\n\n" + (f"Apartados anteriores, ya resueltos:\n{antes}\n\n" if antes else "") + f"Apartado que tienes que resolver:\n{chr(97 + len(buenos))}) {a['pregunta']}"
                try: r = self.pedir("comprobar", texto=t)[0]
                except (self.fallo, IndexError): r = {"valido": False}
                if r["valido"]: buenos.append({**a, "solucion": r["solucion"]}); break
                if cambios == 3: break
                cambios += 1
                a = self.otro_apartado(q, buenos, a, hojas)
        return buenos

    def otro_apartado(self, q, buenos, malo, hojas):
        ya = "\n".join("- " + b["pregunta"][:400] for b in buenos)
        encargo = (f"El ejercicio ya está empezado. Este es su enunciado común, que no puedes cambiar:\n{q['contexto'][:1500]}\n\n" + (f"Apartados que ya tiene:\n{ya}\n\n" if ya else "")
                   + f"Este apartado no sirve, porque pide demostrar algo falso o no se puede resolver con esos datos:\n{malo['pregunta'][:600]}\n\nEscribe en su lugar un único apartado distinto, del mismo tipo, correcto y que se pueda resolver solo con ese enunciado. Compruébalo antes.")
        try: n = self.pedir("ejercicio", texto=numerar(hojas, 9_000), pregunta=encargo, formato="Un solo apartado para un ejercicio que ya tiene enunciado común.", apartados=1)[0]["apartados"][0]
        except (self.fallo, IndexError): return None
        return {**n, "puntos": malo["puntos"]}

    def pregunta(self, x, hojas):
        n = x.get("pagina") or 0
        h = hojas[n - 1] if 0 < n <= len(hojas) else None
        return {"enunciado": x["enunciado"], "solucion": x["solucion"], "tema": x.get("tema") or "", "puntos": x.get("puntos") or 1, "doc": h and h["doc"], "pagina": h and h["pagina"], "dudosa": False}

    def libre(self, temas):
        """Sin copiar ningún formato: cada pregunta sobre temas de una zona distinta de la asignatura."""
        n = max(1, min(30, self.p.get("cantidad", 5)))
        plan = repartir(temas, [("", 2)] * n, self.vistos)
        hechas, ultimo = [], None
        for i in range(0, n, 2):
            self.avisar(f"Redactando las preguntas: {len(hechas)} de {n}", 0.78 + 0.21 * i / n)
            suyos = [t for z in plan[i:i + 2] for t in z]
            hojas, cuantas = material(self.hojas, suyos, 11_000), min(2, n - i)
            for _ in range(2):
                try: d = self.pedir("examen", texto=numerar(hojas, 11_000), pregunta=self.encargo(suyos, hechas), cantidad=cuantas, modelo=self.muestra(self.pecs, " ".join(map(texto, suyos)), 3_500))
                except self.fallo as e: ultimo = e; continue
                hechas += [self.pregunta(x, hojas) for x in d[:cuantas]]
                break
        if not hechas and ultimo: raise ultimo
        return hechas, plan, []
