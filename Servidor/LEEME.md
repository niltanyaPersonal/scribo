# IA de Scribo en tu PC

1. Abre **Iniciar IA de Scribo.bat** y deja la ventana abierta.
2. En el iPad, abre Tailscale y comprueba que está conectado con tu misma cuenta.
3. En Scribo, ve a Ajustes → IA en tu PC y escribe la dirección y el código que salen en la ventana.
4. Pulsa **Comprobar conexión**.

El PC debe estar encendido y sin suspender. Al cerrar la ventana, la IA deja de estar accesible.

## Qué hace

- Solo es accesible dentro de tu red de Tailscale y con el código. No se publica en internet.
- No guarda tus apuntes. El audio se borra del PC al terminar de transcribirlo.
- El código está en `%LOCALAPPDATA%\ScriboIA\codigo.txt`. Bórralo y reinicia para generar otro.

## Modelos

- Preguntas e imágenes: `qwen3.5:9b` en Ollama. Con ocho ejercicios de prueba encontró los cinco errores y puso una pega infundada a uno de los tres correctos. `gemma4:12b` dio por bueno un ejercicio mal resuelto. Fueron textos con letra de imprenta manuscrita, no letra real.
- Voz: Whisper `large-v3-turbo`, por procesador. Dos minutos de audio tardaron cerca de un minuto.

Para cambiar de modelo: variable de entorno `SCRIBO_MODELO`.

Pruebas: `.venv\Scripts\python -m unittest prueba`
