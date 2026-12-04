# AlSound

App de barra de menús para macOS que permite elegir la salida del sistema y ajustar volumen, silencio y salida de cada aplicación. Esta primera versión está compilada para Apple Silicon y macOS 15 o posterior. AirPlay, ecualización, Audio Units y grupos quedan para etapas posteriores.

## Uso

1. Abrí `AlSound.app` y pulsá el isotipo de AlSound en la barra de menús.
2. Elegí la salida del sistema en la fila superior. En cada app, usá el deslizador para el volumen, el botón de silencio y los iconos de salida para dirigir su audio.
3. Al crear la primera ruta, aceptá el permiso de captura de audio del sistema. Si no aparece o el audio queda mudo, abrí Configuración del Sistema → Privacidad y seguridad → Grabación de pantalla y audio del sistema, activá AlSound y volvé a abrir la app.
4. En el pie del panel podés activar el inicio de sesión o salir. Un clic derecho sobre una app permite restablecer su ruta.

Una salida desconectada se omite temporalmente. Los ajustes se guardan en `~/Library/Application Support/AlSound/routes.json`. La app escribe un diagnóstico en `~/Library/Logs/AlSound-status.txt`. No guarda ni transmite audio.

## Calidad de audio

AlSound trabaja con muestras PCM Float32 y aplica el volumen por multiplicación; no codifica el audio en MP3, AAC ni otro formato con pérdida. Con volumen al 100 %, balance centrado y muestras dentro de ±1, el motor vuelve a escribir el valor de cada muestra. Bajar el volumen reduce el nivel, pero no agrega compresión con pérdida.

No prometemos salida idéntica bit a bit en todas las rutas. El tap captura una mezcla estéreo, por lo que una fuente multicanal pierde su distribución de canales. Si la fuente y el dispositivo usan frecuencias distintas, Core Audio puede remuestrear. El motor limita las muestras que superan ±1 para evitar saturación en la salida, y el dispositivo elegido puede agregar su propio procesamiento o códec, por ejemplo Bluetooth. La latencia también puede variar.

## Compilación

```sh
CLANG_MODULE_CACHE_PATH=/private/tmp/alsound-clang-cache swift test --disable-sandbox --scratch-path /private/tmp/alsound-swift-build-v2
bash Packaging/build-app.sh
```

El estilo se controla con `swift format` (incluido en la toolchain de Swift) según `.swift-format`; CI falla si el lint no pasa:

```sh
swift format lint --strict --recursive Sources Tests Package.swift Packaging/generate-brand-assets.swift
swift format --in-place --recursive Sources Tests Package.swift Packaging/generate-brand-assets.swift
```

El paquete resultante está en `build/AlSound.app`. La firma local ad hoc puede hacer que macOS pida el permiso otra vez al recompilar. No hay dependencias de terceros en tiempo de ejecución ni se instala un controlador HAL.

## Identidad visual

Los SVG originales entregados por el autor están en `Brand/`. El isotipo se usa en el icono de la app, la barra de menús y el panel. La interfaz utiliza una variante clara u oscura según el aspecto de macOS. El logotipo escrito requiere la fuente Tosh A, que no está incluida en los archivos; por eso el panel muestra el nombre con tipografía del sistema. Las imágenes de ejecución se generan con `Packaging/generate-brand-assets.swift` a partir de las curvas del isotipo.

## Origen

Adaptado de [SoundRouter](https://github.com/dws741119/SoundRouter), de Daniel Tien. Consultá [NOTICE.md](NOTICE.md) y [LICENSE](LICENSE). La documentación original se conserva en [docs/upstream-README.md](docs/upstream-README.md).
