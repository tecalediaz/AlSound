import CoreAudio
import XCTest

@testable import AudioRouterCore

/// Solo prueba la lógica que no necesita hardware de audio real.
///
/// A propósito no se intenta probar el tap ni el aggregate: solo tienen sentido con dispositivos reales y permiso de TCC,
/// y en CI solo darían un verde falso. Lo que sí hay que cubrir con tests son las reglas de agrupamiento:
/// deciden si «rutear Chrome captura o no el sonido», y son pura transformación de datos.
final class ProcessGroupingTests: XCTestCase {

    private func process(
        _ id: AudioObjectID,
        pid: pid_t,
        bundleID: String?,
        name: String,
        playing: Bool = false
    ) -> AudioProcess {
        AudioProcess(
            id: id, pid: pid, bundleID: bundleID, name: name,
            isPlaying: playing, isRecording: false
        )
    }

    private func owner(_ bundleID: String, _ name: String, pid: pid_t, isUserApp: Bool = true)
        -> AudioProcesses.OwningApplication
    {
        AudioProcesses.OwningApplication(
            pid: pid, bundleID: bundleID, name: name, isUserApplication: isUserApp
        )
    }

    /// Los helpers y servicios XPC tienen que agruparse con la App principal; si no, un tap sobre el proceso principal no captura nada.
    func testHelpersAreGroupedIntoOwningApplication() {
        let processes = [
            process(1, pid: 100, bundleID: "jp.naver.line.mac", name: "LINE"),
            process(2, pid: 101, bundleID: "LINE.AudioService", name: "LINE.AudioService", playing: true),
            process(3, pid: 102, bundleID: "LINE.MediaService", name: "LINE.MediaService"),
        ]
        let line = owner("jp.naver.line.mac", "LINE", pid: 100)

        let groups = AudioProcesses.makeGroups(from: processes) { _ in line }

        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].key, "jp.naver.line.mac")
        XCTAssertEqual(groups[0].name, "LINE")
        XCTAssertEqual(groups[0].processes.count, 3)
        // Todos los process objects del grupo tienen que ir al mismo tap.
        XCTAssertEqual(groups[0].processObjectIDs, [1, 2, 3])
    }

    /// Si cualquier proceso del grupo está sonando, el grupo entero cuenta como reproduciendo.
    func testGroupIsPlayingWhenAnyMemberIsPlaying() {
        let processes = [
            process(1, pid: 100, bundleID: "com.google.Chrome", name: "Google Chrome"),
            process(2, pid: 101, bundleID: "com.google.Chrome.helper", name: "Helper", playing: true),
        ]
        let chrome = owner("com.google.Chrome", "Google Chrome", pid: 100)

        let groups = AudioProcesses.makeGroups(from: processes) { _ in chrome }

        XCTAssertTrue(groups[0].isPlaying)
    }

    /// Los procesos que no pertenecen a ninguna App común cuentan como procesos del sistema y no se muestran por defecto.
    func testProcessWithoutOwnerIsClassifiedAsSystem() {
        let processes = [process(1, pid: 200, bundleID: "com.apple.audiomxd", name: "audiomxd")]

        let groups = AudioProcesses.makeGroups(from: processes) { _ in nil }

        XCTAssertTrue(groups[0].isSystemProcess)
        XCTAssertEqual(groups[0].key, "com.apple.audiomxd")
    }

    /// Los que viven en un .app pero no tienen ícono en el Dock (Centro de control, Siri…) también cuentan como procesos del sistema.
    func testNonRegularApplicationIsClassifiedAsSystem() {
        let processes = [process(1, pid: 300, bundleID: "com.apple.controlcenter", name: "Centro de control")]
        let controlCenter = owner(
            "com.apple.controlcenter", "Centro de control", pid: 300, isUserApp: false
        )

        let groups = AudioProcesses.makeGroups(from: processes) { _ in controlCenter }

        XCTAssertTrue(groups[0].isSystemProcess)
    }

    /// Orden: primero lo que está sonando, después las Apps comunes y al final los procesos del sistema.
    func testSortingPutsPlayingFirstAndSystemLast() {
        let processes = [
            process(1, pid: 100, bundleID: "com.apple.audiomxd", name: "audiomxd"),
            process(2, pid: 101, bundleID: "com.b.app", name: "B App"),
            process(3, pid: 102, bundleID: "com.a.app", name: "A App"),
            process(4, pid: 103, bundleID: "com.z.app", name: "Z App", playing: true),
        ]
        let owners: [pid_t: AudioProcesses.OwningApplication?] = [
            100: nil,
            101: owner("com.b.app", "B App", pid: 101),
            102: owner("com.a.app", "A App", pid: 102),
            103: owner("com.z.app", "Z App", pid: 103),
        ]

        let groups = AudioProcesses.makeGroups(from: processes) { owners[$0] ?? nil }

        XCTAssertEqual(groups.map(\.name), ["Z App", "A App", "B App", "audiomxd"])
    }

    /// Sin bundle ID ni dueño, la clave es el pid, para que varios procesos no se pisen entre sí.
    func testProcessesWithoutBundleIDGetDistinctKeys() {
        let processes = [
            process(1, pid: 400, bundleID: nil, name: "foo"),
            process(2, pid: 401, bundleID: nil, name: "bar"),
        ]

        let groups = AudioProcesses.makeGroups(from: processes) { _ in nil }

        XCTAssertEqual(Set(groups.map(\.key)), ["pid:400", "pid:401"])
    }
}

final class ProcessGroupingOwnerOrderTests: XCTestCase {
    /// Si el primer miembro del grupo no tiene dueño conocido, el dueño del siguiente
    /// no debe perderse: de eso depende que la app se muestre como app y no como sistema.
    func testOwnerIsKeptWhenFirstMemberHasNone() {
        let processes = [
            AudioProcess(
                id: 1, pid: 100, bundleID: "com.example.player", name: "Player", isPlaying: false, isRecording: false),
            AudioProcess(
                id: 2, pid: 200, bundleID: "com.example.player.helper", name: "Helper", isPlaying: false,
                isRecording: false),
        ]
        let player = AudioProcesses.OwningApplication(
            pid: 300, bundleID: "com.example.player", name: "Player App", isUserApplication: true
        )

        let groups = AudioProcesses.makeGroups(from: processes) { pid in pid == 200 ? player : nil }

        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].name, "Player App")
        XCTAssertFalse(groups[0].isSystemProcess)
    }
}
