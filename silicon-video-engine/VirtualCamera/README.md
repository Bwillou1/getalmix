# Caméra Virtuelle macOS (`CoreMediaIO` System Extension Blueprint)

Une **vraie caméra virtuelle macOS** (visible dans Zoom, Discord, OBS, Google Meet) repose sur le framework **`CoreMediaIO`** (`CMIOExtensionProvider`, `CMIOExtensionDevice`, `CMIOExtensionStream`).

> **Important :** macOS exige que la caméra virtuelle soit empaquetée comme une **System Extension signée dans Xcode** (avec `Developer ID` ou équipe de développement Apple + entitlement `com.apple.developer.system-extension.install`). Elle ne peut pas être activée depuis un simple binaire CLI SwiftPM.

## Architecture prête à brancher sur `sve`

```text
[AVCaptureSession Camera]
        │  CVPixelBuffer (IOSurface, Zero-Copy)
        ▼
[SVE MetalProcessor]  ──► 3D LUT + CAS + Bloom + ACES + Vision BG-Remove (Bokeh)
        │  CMSampleBuffer
        ▼
[CMIOExtensionStreamSource] ──► Caméra virtuelle "SVE Studio Cam" (Zoom / OBS / Discord)
```

## Squelette Swift `CMIOExtensionProvider` (macOS 12.3+)

```swift
import CoreMediaIO
import CoreVideo

final class SVEVirtualCamDeviceSource: NSObject, CMIOExtensionDeviceSource {
    private(set) var device: CMIOExtensionDevice!
    private var streamSource: SVEVirtualCamStreamSource!

    init(localizedName: String) {
        super.init()
        let deviceID = UUID()
        self.device = CMIOExtensionDevice(localizedName: localizedName, deviceID: deviceID, legacyDeviceID: nil, source: self)
        self.streamSource = SVEVirtualCamStreamSource(localizedName: "SVE 1080p60", device: device)
        try? device.addStream(streamSource.stream)
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.deviceTransportType, .deviceModel] }
    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let props = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceTransportType) { props.transportType = kIOAudioDeviceTransportTypeVirtual }
        if properties.contains(.deviceModel) { props.model = "SVE Metal 3 Virtual Cam" }
        return props
    }
    func setDeviceProperties(_ deviceProperties: CMIOExtensionDeviceProperties) throws {}
}
```

## Étapes pour l'activer dans Xcode
1. Créer un projet macOS App dans Xcode (`SVEStudio.xcodeproj`).
2. Ajouter une cible **Camera Extension** (`File → New → Target → Camera Extension`).
3. Importer `MetalProcessor.swift`, `MetalShaders.swift` et `LUT3DEngine.swift` dans l'extension pour traiter chaque frame caméra sur le GPU M4 avant `stream.send(...)`.
4. Activer la **System Extension** avec `OSSystemExtensionManager.shared.submitRequest(...)`.
