# Arquitectura

| Carpeta | Contenido | Depende de |
|---|---|---|
| `Core/` | Modelos, geometría, plantillas, formas, almacenamiento, ZIP, copias, índice, plan de sincronización | Foundation |
| `Drawing/` | Tinta, renderizado, selección, portapapeles | Core, PencilKit |
| `Services/` | Sesión, biblioteca, PDF, reconocimiento, miniaturas, sincronización | Core, Drawing |
| `Editor/` | Controlador UIKit del lienzo e interfaz SwiftUI del editor | todo lo anterior |
| `Library/`, `Settings/`, `App/` | Biblioteca, ajustes y ventanas | todo lo anterior |

El proyecto usa carpetas sincronizadas: un fichero nuevo dentro de `Cuartilla/` entra solo en la compilación.

## Datos

```
Application Support/Cuartilla/Library/
  folders.json   stickers.json
  docs/<cuaderno>/
    document.json          título, páginas y su orden, etiquetas, papelera
    pages/<página>.page    tinta y elementos juntos, en un plist binario
    assets/                PDF e imágenes originales; nunca se reescriben
    index.json             texto reconocido y correcciones
```

Se eligieron ficheros en lugar de SwiftData porque cada cuaderno queda aislado (un daño no se propaga), se copia y sincroniza como una unidad, y solo se cargan las páginas visibles.

**Escritura segura** (`SafeFile`): se escribe `x.new` y se fuerza a disco, `x` pasa a `x.bak` y `x.new` pasa a `x`. Un corte en cualquier punto deja una versión completa. Si una página no se puede leer, se avisa y se bloquea su edición; nunca se muestra como vacía ni se sobrescribe.

**Autoguardado** (`DocumentSession`): como mucho un segundo después del primer cambio pendiente, en una cola propia. Al salir de la app o cerrar el cuaderno se guarda en el momento. Si falla, los cambios siguen en memoria, aparece un aviso rojo y se reintenta cada 5 s.

## Escritura

- Cada página visible tiene un `PKCanvasView`. PencilKit pone la latencia baja, la predicción, la presión, la inclinación y el rechazo de palma.
- Durante el pellizco se transforma el contenido; al soltar se vuelve a maquetar a la escala final y el lienzo usa su `zoomScale`, así que la tinta queda nítida.
- Con mucho zoom, el lienzo y el papel cubren solo una ventana alrededor de lo visible. La memoria no crece con la ampliación.
- El papel se dibuja en segundo plano. Un PDF pesado no detiene el lápiz.
- El deshacer de PencilKit está desactivado: hay un único historial para tinta y elementos.

## Capas de una página

Papel → elementos bajo la tinta → tinta → elementos sobre la tinta. Pantalla, miniaturas, imágenes y PDF usan el mismo `PageRenderer`.
