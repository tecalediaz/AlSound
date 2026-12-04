import CoreAudio
import XCTest

@testable import AudioRouterCore

final class RouteSettingsTests: XCTestCase {

    func testSourceAudioIsMutedOnlyWhileTheRouteIsActive() {
        XCTAssertEqual(RouteEngine.tapMuteBehavior(for: .muteOriginal), .mutedWhenTapped)
        XCTAssertEqual(RouteEngine.tapMuteBehavior(for: .keepOriginal), .unmuted)
    }

    /// isPassthrough decide si hay que crear un tap. Si se equivoca, o intercepta audio sin motivo
    /// o la configuración del usuario no tiene efecto, así que cada campo por sí solo tiene que poder cambiar el resultado.
    func testIsPassthroughOnlyWhenEverythingIsDefault() {
        XCTAssertTrue(RouteSettings().isPassthrough)

        XCTAssertFalse(RouteSettings(outputDeviceUID: "SomeDevice").isPassthrough)
        XCTAssertFalse(RouteSettings(volume: 0.5).isPassthrough)
        XCTAssertFalse(RouteSettings(muted: true).isPassthrough)
        XCTAssertFalse(RouteSettings(balance: -0.3).isPassthrough)
    }

    /// La configuración se guarda en routes.json; al agregar o quitar campos hay que garantizar que los archivos viejos se sigan leyendo.
    func testCodableRoundTrip() throws {
        let original = RouteSettings(
            outputDeviceUID: "BuiltInSpeakerDevice",
            volume: 0.35,
            muted: true,
            balance: 0.5,
            displayName: "Spotify"
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(RouteSettings.self, from: data)

        XCTAssertEqual(decoded, original)
    }
}

final class CoreAudioErrorTests: XCTestCase {

    /// Los códigos de error de Core Audio son four-char codes; imprimir el número directamente no se entiende.
    /// Esta conversión es la única pista al depurar, así que vale la pena probarla.
    func testFourCharCodeIsRestoredInDescription() {
        // 'nope' = código legible al estilo de kAudioHardwareUnknownPropertyError
        let status = OSStatus(bitPattern: 0x6E6F_7065)  // "nope"
        let error = CoreAudioError(status: status, operation: "prueba")

        XCTAssertTrue(error.description.contains("'nope'"), error.description)
        XCTAssertTrue(error.description.contains("prueba"))
    }

    /// Los códigos con caracteres no imprimibles tienen que mostrarse como número, no como basura.
    func testNonPrintableStatusFallsBackToNumber() {
        let error = CoreAudioError(status: -50, operation: "prueba")

        XCTAssertTrue(error.description.contains("-50"), error.description)
        XCTAssertFalse(error.description.contains("'"), error.description)
    }
}
