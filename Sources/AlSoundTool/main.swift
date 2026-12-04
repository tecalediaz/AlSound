import AudioRouterCore
import CoreAudio
import Foundation

// A propósito no se usa swift-argument-parser: esta CLI tiene pocos argumentos y, parseándolos a mano,
// el proyecto se mantiene sin dependencias externas y compila incluso sin conexión.

let usage = """
    AlSoundTool — ruteo de audio por app con process taps de Core Audio

    Uso:
      AlSoundTool devices                         Lista todos los dispositivos de audio
      AlSoundTool apps [--system] [--raw]         Lista todas las fuentes de reproducción (--system incluye procesos del sistema, --raw no agrupa)
      AlSoundTool route <App> [opciones]          Manda el audio de una app al dispositivo indicado (en primer plano; Ctrl-C para terminar)
      AlSoundTool default-output <dispositivo>    Cambia el dispositivo de salida predeterminado del sistema
      AlSoundTool default-input <dispositivo>     Cambia el dispositivo de entrada predeterminado del sistema
      AlSoundTool volume [0-1]                    Lee o ajusta el volumen del dispositivo de salida actual
      AlSoundTool listen <dispositivo>            Monitorea el nivel de un dispositivo de entrada

    Opciones de route:
      --to <dispositivo>    Dispositivo de salida destino (acepta coincidencias parciales del nombre; si se omite, usa la salida actual del sistema)
      --volume <0-1>        Multiplicador de volumen; 1 es el volumen original (no amplifica)
      --balance <-1-1>      Balance izquierda/derecha
      --mute                Silencia (equivale a mutear esta app, pero sigue ocupando el tap)
      --keep-original       No silencia la salida original de la app de origen (diagnóstico: permite medir el tap sin cortar lo que estás escuchando)
      --debug               Muestra el formato del tap, la disposición de los buffers y estadísticas de llamadas al IOProc
      --meter               Muestra en forma continua el nivel de los canales izquierdo y derecho, para confirmar que las muestras realmente fluyen
      --seconds <n>         Termina y restaura automáticamente después de n segundos (por defecto corre hasta Ctrl-C)

    Opciones globales:
      --log <ruta>          Escribe la salida en un archivo (al ejecutarse dentro de la .app no hay stdout disponible)

    <App> y <dispositivo> aceptan solo una parte del nombre, por ejemplo:
      AlSoundTool route music --to parlantes --volume 0.4
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("Error: " + message + "\n").utf8))
    exit(1)
}

func resolveDevice(_ query: String, in devices: [AudioDevice] = AudioDevices.outputs()) -> AudioDevice {
    if let exact = devices.first(where: { $0.name.caseInsensitiveCompare(query) == .orderedSame })
        ?? devices.first(where: { $0.uid == query })
    {
        return exact
    }
    let matches = devices.filter { $0.name.localizedCaseInsensitiveContains(query) }
    switch matches.count {
    case 0: fail("No se encontró el dispositivo de salida «\(query)». Usá `AlSoundTool devices` para ver la lista.")
    case 1: return matches[0]
    default:
        fail("«\(query)» coincide con varios dispositivos: \(matches.map(\.name).joined(separator: ", "))")
    }
}

func resolveProcesses(_ query: String) -> [AudioProcess] {
    // Se compara contra los grupos: si la búsqueda da con un helper, se devuelven también todos los procesos de su app.
    // El audio de navegadores, Slack y LINE lo emiten sus helpers; con un tap solo sobre el proceso principal no se oye nada.
    let groups = AudioProcesses.searchGroups(query)
    guard !groups.isEmpty else {
        fail(
            "No se encontró ninguna fuente de reproducción cuyo nombre contenga «\(query)». Usá `AlSoundTool apps` para ver la lista."
        )
    }
    if groups.count > 1 {
        // Si alguna coincide exactamente con el nombre, tiene prioridad; si no, se le pide al usuario que sea más específico.
        if let exact = groups.first(where: { $0.name.caseInsensitiveCompare(query) == .orderedSame }) {
            return exact.processes
        }
        fail("«\(query)» coincide con varias fuentes de reproducción: \(groups.map(\.name).joined(separator: ", "))")
    }
    return groups[0].processes
}

func printDevices() {
    let devices = AudioDevices.all().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    let defaultOutput = AudioDevices.defaultOutput()
    let defaultInput = AudioDevices.defaultInput()

    print("Dispositivos:")
    for device in devices {
        var tags: [String] = [device.transport]
        if device.outputChannels > 0 { tags.append("out \(device.outputChannels)ch") }
        if device.inputChannels > 0 { tags.append("in \(device.inputChannels)ch") }
        var marks = ""
        if device.uid == defaultOutput?.uid { marks += " ←salida predeterminada" }
        if device.uid == defaultInput?.uid { marks += " ←entrada predeterminada" }
        print("  \(device.name)  [\(tags.joined(separator: ", "))]\(marks)")
    }
}

func printApps(showRaw: Bool, showSystem: Bool) {
    if showRaw {
        // Lista cruda de procesos, sin agrupar, para depuración.
        let processes = AudioProcesses.all()
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        print("Procesos de audio (sin agrupar, \(processes.count) en total):")
        for process in processes {
            var tags: [String] = []
            if process.isPlaying { tags.append("reproduciendo") }
            if process.isRecording { tags.append("grabando") }
            let state = tags.isEmpty ? "inactivo" : tags.joined(separator: "/")
            print("  \(process.name)  pid \(process.pid)  [\(state)]  \(process.bundleID ?? "")")
        }
        return
    }

    let groups = AudioProcesses.groups().filter { showSystem || !$0.isSystemProcess }
    guard !groups.isEmpty else {
        print("No se encontró ninguna fuente de reproducción.")
        return
    }

    print("Fuentes de reproducción (\(groups.count) en total):")
    for group in groups {
        var tags: [String] = []
        if group.isPlaying { tags.append("reproduciendo") }
        if group.isRecording { tags.append("grabando") }
        if group.isSystemProcess { tags.append("sistema") }
        let state = tags.isEmpty ? "inactivo" : tags.joined(separator: "/")
        print("  \(group.name)  [\(state)]  \(group.bundleID ?? "")")
        // Si una app tiene varios procesos que emiten audio, se listan; el ruteo se aplica a todos juntos.
        if group.processes.count > 1 {
            for process in group.processes {
                print("      ↳ \(process.name)  pid \(process.pid)")
            }
        }
    }
}

// MARK: - Análisis de argumentos

var arguments = Array(CommandLine.arguments.dropFirst())

// Al lanzarse dentro de la .app con `open` no hay terminal que reciba la salida, así que se puede redirigir a un archivo.
if let logIndex = arguments.firstIndex(of: "--log"), logIndex + 1 < arguments.count {
    let path = arguments[logIndex + 1]
    arguments.removeSubrange(logIndex...(logIndex + 1))
    freopen(path, "w", stdout)
    freopen(path, "a", stderr)
    setvbuf(stdout, nil, _IOLBF, 0)
}

guard let command = arguments.first else {
    print(usage)
    exit(0)
}
arguments.removeFirst()

@MainActor
func takeOption(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name) else { return nil }
    guard index + 1 < arguments.count else { fail("Falta un valor después de \(name)") }
    let value = arguments[index + 1]
    arguments.removeSubrange(index...(index + 1))
    return value
}

@MainActor
func takeFlag(_ name: String) -> Bool {
    guard let index = arguments.firstIndex(of: name) else { return false }
    arguments.remove(at: index)
    return true
}

switch command {
case "devices":
    printDevices()

case "apps":
    printApps(showRaw: takeFlag("--raw"), showSystem: takeFlag("--system"))

case "default-output", "default-input":
    guard let query = arguments.first else { fail("Indicá el nombre del dispositivo") }
    let device = resolveDevice(query)
    do {
        if command == "default-output" {
            try AudioDevices.setDefaultOutput(device)
        } else {
            try AudioDevices.setDefaultInput(device)
        }
        print("Se cambió a «\(device.name)»")
    } catch {
        fail("\(error)")
    }

case "volume":
    guard let device = AudioDevices.defaultOutput() else {
        fail("No se encontró el dispositivo de salida predeterminado")
    }
    if let value = arguments.first {
        guard let volume = Float(value) else { fail("El volumen tiene que ser un número entre 0 y 1") }
        do {
            try AudioDevices.setVolume(volume, on: device)
            print("Volumen de «\(device.name)» ajustado a \(Int(volume * 100))%")
        } catch {
            fail("\(error)")
        }
    } else if let current = AudioDevices.volume(of: device) {
        print("Volumen actual de «\(device.name)»: \(Int(current * 100))%")
    } else {
        print("«\(device.name)» no admite control de volumen por software")
    }

case "route":
    let mute = takeFlag("--mute")
    let showMeter = takeFlag("--meter")
    let showDebug = takeFlag("--debug")
    let keepOriginal = takeFlag("--keep-original")
    let secondsOption = takeOption("--seconds")
    let target = takeOption("--to")
    let volumeOption = takeOption("--volume")
    let balanceOption = takeOption("--balance")
    guard let appQuery = arguments.first else { fail("Indicá qué app querés rutear") }

    let processes = resolveProcesses(appQuery)
    let device =
        target.map { resolveDevice($0) }
        ?? {
            guard let output = AudioDevices.defaultOutput() else {
                fail("No se encontró el dispositivo de salida predeterminado")
            }
            return output
        }()

    let engine = RouteEngine(
        label: processes[0].name,
        processObjectIDs: processes.map(\.id),
        outputDeviceUID: device.uid
    )
    if let volumeOption {
        guard let volume = Float(volumeOption) else { fail("--volume tiene que ser un número") }
        engine.volume = volume
    }
    if let balanceOption {
        guard let balance = Float(balanceOption) else { fail("--balance tiene que ser un número") }
        engine.balance = balance
    }
    engine.isMuted = mute
    if keepOriginal { engine.sourceBehavior = .keepOriginal }
    engine.diagnosticsEnabled = showDebug

    do {
        try engine.start()
    } catch {
        fail(
            """
            \(error)

            Si el error es 'priv' o tiene que ver con permisos, este proceso todavía no tiene autorización para capturar audio.
            Si lo ejecutás desde la terminal, andá a «Configuración del Sistema → Privacidad y seguridad → Grabación de pantalla y audio del sistema»,
            activá ahí tu app de terminal y volvé a ejecutarlo.
            """)
    }

    let names = processes.map(\.name).joined(separator: ", ")
    print(
        "«\(names)» se redirigió a «\(device.name)» (volumen \(Int(engine.volume * 100))%\(engine.isMuted ? ", silenciado" : ""))"
    )
    print("Presioná Ctrl-C para terminar y restaurar.")

    // El tap y el agregado dependen de este proceso y desaparecen al salir, así que hay que quedarse en primer plano.
    signal(SIGINT, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    source.setEventHandler {
        engine.stop()
        print("\nRuteo restaurado.")
        exit(0)
    }
    source.resume()

    if let secondsOption {
        guard let seconds = Double(secondsOption) else { fail("--seconds tiene que ser un número") }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            engine.stop()
            print("Ruteo restaurado.")
            exit(0)
        }
    }

    var keepAlive: [Any] = []

    if showDebug {
        setvbuf(stdout, nil, _IOLBF, 0)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        keepAlive.append(timer)
        timer.schedule(deadline: .now() + 1, repeating: .seconds(1))
        timer.setEventHandler {
            let d = engine.diagnostics
            print(
                """
                ── Diagnóstico ───────────────────
                formato tap     \(d.tapFormat)
                formato salida  \(d.outputFormat)
                offset input    \(d.inputBufferOffset)
                inputs desact.  \(d.disabledDeviceInputStreams) streams
                llamadas IOProc \(d.ioProcCalls)
                input buffers   \(d.inputBuffers)   frames \(d.inputFrames)
                output buffers  \(d.outputBuffers)   frames \(d.outputFrames)
                pico crudo tap  \(String(format: "%.6f", d.rawInputPeak))
                salida anticip. \(d.bailReason)
                """)
        }
        timer.resume()
    }
    _ = keepAlive

    if showMeter {
        // Si la salida va a un archivo, stdout tiene buffer completo por defecto y los niveles quedarían trabados en el buffer.
        setvbuf(stdout, nil, _IOLBF, 0)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(250))
        timer.setEventHandler {
            let levels = engine.levels
            func bar(_ value: Float) -> String {
                let filled = Int((min(1, value) * 20).rounded())
                return String(repeating: "█", count: filled)
                    + String(repeating: "·", count: 20 - filled)
            }
            print(
                "L \(bar(levels.left)) \(String(format: "%5.3f", levels.left))   "
                    + "R \(bar(levels.right)) \(String(format: "%5.3f", levels.right))")
        }
        timer.resume()
        dispatchMain()
    }

    dispatchMain()

case "listen":
    let showMeter = takeFlag("--meter")
    let secondsOption = takeOption("--seconds")
    guard let deviceQuery = arguments.first else { fail("Indicá qué dispositivo querés monitorear") }
    let device = resolveDevice(deviceQuery, in: AudioDevices.inputs())

    let monitor = InputMonitor(deviceUID: device.uid)
    do {
        try monitor.start()
    } catch {
        fail("\(error)")
    }
    print("Monitoreando el nivel de entrada de «\(device.name)». Presioná Ctrl-C para terminar.")

    signal(SIGINT, SIG_IGN)
    let listenSignal = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    listenSignal.setEventHandler {
        monitor.stop()
        exit(0)
    }
    listenSignal.resume()

    var listenKeepAlive: [Any] = [listenSignal]

    if let secondsOption {
        guard let seconds = Double(secondsOption) else { fail("--seconds tiene que ser un número") }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            monitor.stop()
            print("Monitoreo terminado.")
            exit(0)
        }
    }

    if showMeter {
        setvbuf(stdout, nil, _IOLBF, 0)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        listenKeepAlive.append(timer)
        timer.schedule(deadline: .now(), repeating: .milliseconds(250))
        timer.setEventHandler {
            let levels = monitor.currentLevels
            func bar(_ value: Float) -> String {
                let filled = Int((min(1, value) * 20).rounded())
                return String(repeating: "█", count: filled) + String(repeating: "·", count: 20 - filled)
            }
            print(
                "\(device.name)  L \(bar(levels.left)) \(String(format: "%5.3f", levels.left))   "
                    + "R \(bar(levels.right)) \(String(format: "%5.3f", levels.right))   "
                    + "IOProc \(monitor.ioProcCalls)")
        }
        timer.resume()
    }
    _ = listenKeepAlive
    dispatchMain()

case "-h", "--help", "help":
    print(usage)

default:
    fail("Comando desconocido: «\(command)»\n\n\(usage)")
}
