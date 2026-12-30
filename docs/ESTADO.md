# Estado

## Verificación

| Comprobación (versión del 27-12-2026) | Resultado |
|---|---|
| Compilación para iPad con Xcode 27.1 | Correcta |
| 85 pruebas en simulador de iPad y una de uso real (escribir, cierre forzado, reabrir) | Superadas |
| Copia completa: enviar al servidor, verificar, descargar, restaurar y comparar, en simulador | Superada |
| Simulacro completo con una IA de mentira: preparar, escribir, corregir y poner nota | Superado |
| Servidor: 12 pruebas, y 300 MB de ida y vuelta por Tailscale en el mismo PC | Superadas |
| IA real con apuntes tecleados: preguntar, tarjetas, examen y paso a paso | Un caso de cada; soluciones correctas |
| Versión `fabcd97` en el iPad de Nil | Instalada y en uso |
| **Esta versión en el iPad: Pencil, letra real, calendario, avisos y copia por wifi** | **Pendiente** |

En una versión anterior, dos pruebas no encontraron la página guardada a los 2 s. Se subió la prioridad del guardado y la prueba pasó a esperar hasta 10 s; la causa más probable es la baja prioridad con la máquina cargada, pero no se ha demostrado.

El simulador no reproduce presión, inclinación, latencia ni rechazo de la palma. Lo que no aparece en la tabla está escrito, pero no comprobado.

## Implementado

**Escritura.** Bolígrafo, pluma, rotulador, lápiz y subrayador, con grosor, color y opacidad. Favoritos y recientes. Dedo opcional. Doble toque y apretar configurables. Regla. Ventana ampliada con avance automático. Solo lectura. Deshacer con dos dedos.

**Edición.** Borrador por trazo y parcial. Lazo libre y rectangular. Mover, escalar, girar, estirar, duplicar, copiar, cortar y pegar. Color y grosor de trazos existentes. Agrupar, bloquear y ordenar. Seis formas y reconocimiento al mantener el lápiz. Texto con fuente, tamaño, color y alineación. Imágenes con recorte no destructivo. Pegatinas propias y emoji.

**Biblioteca.** Portadas, carpetas anidadas, etiquetas, favoritos, recientes, papelera y búsqueda. Páginas con miniaturas, arrastrar para ordenar, duplicar, insertar, marcadores y papelera de 30 días. Diez tipos de papel, incluidas plantillas propias. Continuo o paginado. Varias ventanas.

**PDF.** Importar desde Archivos o Compartir, anotar, buscar en su texto y exportar cuaderno, página o imagen. Se conserva el original.

**Carpetas.** Traer carpetas enteras del PC, con sus subcarpetas, o de la app Archivos. Repetir la importación no duplica y señala lo que ha cambiado. Word y PowerPoint se convierten en el PC.

**Resúmenes.** Un cuaderno de resumen editable por cada módulo elegido, leyendo todas sus páginas por partes.

**Datos.** Autoguardado, recuperación, copia completa en ZIP con restauración verificada, cuaderno suelto `.scribo` y sincronización opcional con una carpeta.

**Estudio.** Gráficas de hasta cinco funciones, calculadora, fórmulas LaTeX, bloques de código con colores en once lenguajes, líneas de tiempo y mapas conceptuales. Son objetos: se mueven, escalan y vuelven a editar. Modo diagrama (endereza al dibujar) y «Enderezar diagrama» sobre una selección. Diccionario y traducción de Apple. Grabación de clases.

**Repaso.** Tapar zonas con el lápiz o todos los textos de una lámina, tarjetas a mano o preparadas por la IA, y repetición espaciada (familia SM-2) que se adelanta si hay examen.

**Lectura de la asignatura.** El simulacro lo prepara entero el PC (`Servidor/examen.py`): el iPad manda los documentos, guarda el encargo en `Exam.job` y lo recoge al volver, así que se puede cambiar de app o cerrar Scribo. El encargo sobrevive a un reinicio del PC. Antes de redactar, la IA lee por partes todas las páginas con texto de los recursos y las PEC y guarda una lista de temas en `docs/<id>/outline.json`. Los ejercicios se reparten por zonas distintas de esa lista y cada simulacro empieza por los temas que aún no han salido. «Preguntar» también la aprovecha.

**Exámenes.** Copian el formato del examen o la PEC elegidos (ejercicios, apartados, puntos y duración) con contenido de los recursos; cada apartado se resuelve por separado para comprobarlo; si no sale, se cambia solo ese y, si no hay manera, se quita y sus puntos se reparten. También en formato libre, con preguntas repartidas por todo el temario, que no pasan por esa comprobación por apartados. Se pueden dejar a medias con el reloj parado, pedir pistas, el siguiente paso, la teoría o la solución, y finalizar y corregir desde el propio cuaderno; simulacro preparado por la IA en un cuaderno con una página por pregunta y reloj; corrección sobre la foto de cada respuesta, con nota editable y temas que repasar.

**Encontrar.** Preguntar a varios cuadernos (búsqueda local BM25 y respuesta de la IA con páginas citadas), enlaces entre páginas, índice automático insertable y palabras encontradas resaltadas.

**Calendario.** Calendarios del iPad mediante EventKit, suscripción por enlace `.ics`, cuenta atrás de exámenes y entregas.

**Ciencias.** Resolver paso a paso, tablas de datos con gráfica y recta de ajuste, unidades, tabla periódica, masa molar y tabla muda.

**Varias tareas.** Las respuestas de la IA se preparan en el PC y esperan aunque se cierre la ventana o se cambie de app. Se pueden arrastrar imágenes y texto desde otra app.

**Copia diaria en el PC y avisos.** El PC comprueba huella y contenido antes de aceptar la copia y conserva 14 días y 12 meses. Avisos locales de repaso, exámenes y caducidad de la firma.

**IA en el PC (opcional).** Carpeta `Servidor/`: explicar, dar pistas, buscar errores, resumir, preguntar, definir, traducir, corregir, pasar a limpio fórmulas y código, crear cronologías y mapas, y transcribir clases. El resultado nunca sustituye a los apuntes: se revisa y se inserta aparte.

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
| Resaltar una palabra manuscrita | La posición la da Vision, que lee peor la letra que el buscador. | Lleva a la página y avisa si no puede señalar el sitio. |
| Copia diaria | iPadOS no deja a la app trabajar cuando quiera. | Se hace al usar Scribo, con el PC encendido y su ventana abierta. No usa datos móviles. |
| Tarjetas y exámenes en la carpeta de iCloud | La sincronización va por cuadernos. | Entran en las copias completas, en el PC o en ZIP. |
| Lectura completa | La primera vez tarda (unos 20 s por cada 6 páginas densas) y el PC tiene que seguir encendido con la IA abierta. Scribo solo hace falta abierto mientras envía los documentos y reconoce páginas escaneadas. No hay aviso en el iPad al terminar. Los dibujos y figuras sin texto no se leen. | Se guarda: después solo se releen las páginas que cambien. La ficha del examen dice cuántas páginas no tienen texto. |
| Excel, vídeos y ZIP | No se importan. | Guardar el Excel como PDF. |
| PDF con contraseña | No se pide la contraseña. | Importar una copia sin protección. |
| Copias de más de 4 GB | Límite del ZIP clásico. | Exportar cuadernos por separado. |

## Pendiente

1. Probar esta versión en el iPad y la corrección de exámenes con letra real.
2. Ajuste fino con el Apple Pencil: umbrales de formas, avance de la ventana ampliada y tamaño de los tiradores.
3. Medir memoria y fluidez con un PDF de más de 300 páginas.
4. Guías de alineación entre objetos (ahora solo se ajustan los ángulos).
5. Enlaces internos de los PDF.
6. Varias páginas seleccionadas a la vez en el gestor.
