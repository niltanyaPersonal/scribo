# Cuartilla

App nativa de apuntes para iPad con Apple Pencil. Swift, SwiftUI, PencilKit, PDFKit y Vision. Sin cuentas, sin servidores y sin dependencias externas. Requiere iPadOS 17 o posterior y Xcode 16 o posterior (Xcode 27 para el reconocimiento de trazos de iPadOS 27).

- [Qué está hecho, qué limita y qué falta](docs/ESTADO.md)
- [Arquitectura y formato de los datos](docs/ARQUITECTURA.md)

## Instalar en el iPad

### Con un Mac

1. Abre `Cuartilla.xcodeproj` en Xcode.
2. **Xcode › Settings › Accounts › +** y entra con tu Apple ID.
3. En el panel izquierdo elige el proyecto **Cuartilla**, después el *target* **Cuartilla** y la pestaña **Signing & Capabilities**. Deja marcado *Automatically manage signing* y en **Team** elige tu nombre (*Personal Team*).
4. Si Xcode dice que el identificador no está disponible, cambia **Bundle Identifier** por otro tuyo. No lo vuelvas a cambiar: iPadOS trataría la app como otra distinta, sin tus cuadernos.
5. Conecta el iPad por USB y acepta «Confiar en este ordenador».
6. En el iPad: **Ajustes › Privacidad y seguridad › Modo de desarrollador**, actívalo y reinicia. La opción aparece después de conectar el iPad a Xcode.
7. Arriba en Xcode elige tu iPad como destino y pulsa ▶.
8. La primera vez, en el iPad: **Ajustes › General › VPN y gestión de dispositivos**, tu Apple ID, **Confiar**.

### Sin Mac, desde Windows

Xcode solo existe para macOS, pero GitHub puede compilar la app en uno de sus Mac:

1. Sube esta carpeta a un repositorio **privado** de GitHub. `.github/workflows/build.yml` compila, pasa las pruebas y genera `Cuartilla.ipa`.
2. En la pestaña **Actions**, abre la última ejecución y descarga **Cuartilla-ipa**. Descomprímelo.
3. Instala el `.ipa` con una herramienta que lo firme con tu Apple ID, como Sideloadly o AltStore. Son programas de terceros y piden tu Apple ID: valora usar uno secundario.
4. Activa el Modo de desarrollador y confía en el certificado (pasos 6 y 8 de arriba).

### Con un Apple ID gratuito

- La firma **caduca a los 7 días**. La app deja de abrirse, pero los cuadernos siguen ahí: vuelve a instalar encima, con el mismo identificador y **sin borrar la app**.
- **Borrar la app borra los cuadernos.** Crea antes una copia en Ajustes › Copias de seguridad.
- Con el Apple Developer Program (de pago), la firma dura un año.

## Pruebas

- En Xcode: **⌘U** con un simulador de iPad. Ejecuta todas, incluidas las de PencilKit y PDF.
- Solo el núcleo, por consola: `swift test`.

## Primeras comprobaciones en el iPad

El simulador no reproduce el Apple Pencil. Antes de confiarle apuntes importantes:

1. Escribe una página entera apoyando la mano. No deben aparecer marcas de la palma.
2. Haz zoom con dos dedos y sigue escribiendo: el trazo debe verse nítido y caer bajo la punta.
3. Escribe algo, espera dos segundos, cierra la app desde el selector de apps y vuelve a abrirla.
4. Selecciona con el lazo, mueve, gira, deshaz y rehaz.
5. Importa un PDF, subráyalo, expórtalo y ábrelo en Archivos.
6. Crea una copia de seguridad y guárdala fuera del iPad.
