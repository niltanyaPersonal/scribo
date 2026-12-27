# Scribo en tu PC: IA y copias

1. Abre **Iniciar IA de Scribo.bat** y deja la ventana abierta.
2. En el iPad, abre Tailscale y comprueba que está conectado con tu misma cuenta.
3. En Scribo, ve a Ajustes → IA en tu PC y escribe la dirección y el código que salen en la ventana.
4. Pulsa **Comprobar conexión**.

El PC debe estar encendido y sin suspender. Al cerrar la ventana no hay IA ni copias. **Abrir siempre con Windows.bat** la abre minimizada al encender el PC.

## Carpetas de asignaturas

1. Abre **Elegir carpetas de asignaturas.bat** y añade las carpetas que quieras tener a mano.
2. En el iPad: Scribo → botón + → **Traer carpetas de mi PC**, marca lo que quieras y pulsa Traer.

Scribo solo lee esas carpetas: no cambia ni borra nada en ellas. Llegan PDF, imágenes, texto y código. Los Word y PowerPoint se convierten en PDF con el Office de este PC, trabajando sobre una copia; el PDF queda guardado en `%LOCALAPPDATA%\ScriboIA\convertidos`. Si junto a un Word hay un PDF con el mismo nombre, solo se trae el PDF. Vídeos, Excel y ZIP no se traen.

## Copias

Una al día, en la carpeta `Copias de Scribo` de tu usuario. Cada una se comprueba entera antes de darla por buena. Se conservan las tres últimas, una por día de los últimos 14 días con copia y una por mes de los últimos 12. No se toca ningún otro archivo de esa carpeta.

Para recuperar: Scribo → Ajustes → Copia automática en tu PC → Recuperar una copia del PC. También puedes pasar el ZIP al iPad y usar «Restaurar una copia».

## Qué hace

- Solo es accesible dentro de tu red de Tailscale y con el código. No se publica en internet.
- Las preguntas y respuestas están solo en memoria, como mucho un día. En disco solo quedan las copias. El audio se borra del PC al terminar de transcribirlo.
- El código está en `%LOCALAPPDATA%\ScriboIA\codigo.txt`. Bórralo y reinicia para generar otro.

## Modelos

- Preguntas e imágenes: `qwen3.5:9b` en Ollama. Con ocho ejercicios de prueba encontró los cinco errores y puso una pega infundada a uno de los tres correctos. `gemma4:12b` dio por bueno un ejercicio mal resuelto. Fueron textos con letra de imprenta manuscrita, no letra real.
- Voz: Whisper `large-v3-turbo`, por procesador. Dos minutos de audio tardaron cerca de un minuto.

Para cambiar de modelo: variable de entorno `SCRIBO_MODELO`.

`ollama_falsa.py` imita a la IA para las pruebas de la app; no hace falta para usar Scribo.

Pruebas: `.venv\Scripts\python -m unittest prueba`
