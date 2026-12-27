# Estado

## Verificación

| Comprobación | Resultado |
|---|---|
| Núcleo (`Core/`) compilado con Swift 6.4.4 para WebAssembly | Compila |
| Pruebas del núcleo | 32 superadas; 1 omitida porque ese entorno no copia carpetas |
| Análisis sintáctico de todo el código | Sin errores |
| **Compilación de la app con el SDK de iPadOS** | **Pendiente: necesita macOS** |
| **Pruebas de PencilKit, PDF y autoguardado** (`InkTests`) | **Escritas, sin ejecutar** |
| **Uso en un iPad con Apple Pencil** | **Pendiente** |

Hasta completar las tres últimas, «implementado» significa que el código está escrito, no que se haya visto funcionar. Es normal que la primera compilación pida correcciones.

## Implementado

**Escritura.** Bolígrafo, pluma, rotulador, lápiz y subrayador, con grosor, color y opacidad. Favoritos y recientes. Dedo opcional. Doble toque y apretar configurables. Regla. Ventana ampliada con avance automático. Solo lectura. Deshacer con dos dedos.

**Edición.** Borrador por trazo y parcial. Lazo libre y rectangular. Mover, escalar, girar, estirar, duplicar, copiar, cortar y pegar. Color y grosor de trazos existentes. Agrupar, bloquear y ordenar. Seis formas y reconocimiento al mantener el lápiz. Texto con fuente, tamaño, color y alineación. Imágenes con recorte no destructivo. Pegatinas propias y emoji.

**Biblioteca.** Portadas, carpetas anidadas, etiquetas, favoritos, recientes, papelera y búsqueda. Páginas con miniaturas, arrastrar para ordenar, duplicar, insertar, marcadores y papelera de 30 días. Diez tipos de papel, incluidas plantillas propias. Continuo o paginado. Varias ventanas.

**PDF.** Importar desde Archivos o Compartir, anotar, buscar en su texto y exportar cuaderno, página o imagen. Se conserva el original.

**Datos.** Autoguardado, recuperación, copia completa en ZIP con restauración verificada, cuaderno suelto `.cuartilla` y sincronización opcional con una carpeta.

## Limitaciones

| Tema | Motivo | Alternativa incluida |
|---|---|---|
| Catalán manuscrito | Depende de los idiomas que ofrezca iPadOS; Apple documenta 29 sin que hayamos podido confirmar el catalán. | Ajustes consulta y muestra lo que admite tu iPad. Si falta, se lee con los otros idiomas y puedes corregir el texto. |
| Reconocimiento antes de iPadOS 27 | `PKStrokeRecognizer` no existe. | Vision sobre la imagen de la tinta: local, pero menos preciso con letra manuscrita. |
| iCloud nativo (CloudKit) | Un Apple ID gratuito no puede firmar apps con iCloud. | Sincronización con una carpeta de iCloud Drive. Ocurre al abrir y cerrar, no en tiempo real. |
| Eliminar para siempre | Por prudencia, no borra el cuaderno de la carpeta sincronizada ni de otros dispositivos. | Bórralo a mano en esa carpeta. |
| Orden entre tinta y objetos | PencilKit mantiene la tinta en una sola capa. | Cada objeto va por encima o por debajo de toda la tinta. |
| Agrupar o bloquear tinta | Los trazos no admiten marcas propias. | Se convierten en un grupo, que el borrador no toca hasta desagrupar. |
| Tinta en el PDF exportado | PencilKit solo la ofrece como imagen. | Se integra a 288 ppp; el texto original sigue siendo vectorial. |
| Mismo cuaderno en dos ventanas | Dos editores se pisarían. | Dos cuadernos distintos sí, uno al lado del otro. |
| PDF con contraseña | No se pide la contraseña. | Importar una copia sin protección. |
| Copias de más de 4 GB | Límite del ZIP clásico. | Exportar cuadernos por separado. |

## Pendiente

1. Primera compilación en macOS, ejecutar `InkTests` y corregir lo que aparezca.
2. Ajuste fino con el Apple Pencil: umbrales de formas, avance de la ventana ampliada y tamaño de los tiradores.
3. Medir memoria y fluidez con un PDF de más de 300 páginas.
4. Resaltar en la página las palabras encontradas al buscar.
5. Guías de alineación entre objetos (ahora solo se ajustan los ángulos).
6. Enlaces internos de los PDF.
7. Varias páginas seleccionadas a la vez en el gestor.
