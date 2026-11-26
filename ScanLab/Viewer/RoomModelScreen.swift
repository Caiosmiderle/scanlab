import SwiftUI
import SceneKit
import UIKit
import ScanCore

/// Um modelo 3D de cômodo gravado pelo RoomPlan (arquivo `.usdz` em `outputs/`).
struct RoomModelFile: Identifiable, Hashable {
    let url: URL
    let title: String
    /// Ordem na lista: o apartamento inteiro primeiro, depois cada cômodo.
    let order: Int

    var id: URL {
        return url
    }

    /// Modelos de um item do RoomPlan, na ordem em que fazem sentido mostrar.
    /// Os nomes vêm de `RoomScanSaver`: `apartamento-<id>.usdz`,
    /// `comodo-N-malha.usdz` e `comodo-N-parametrico.usdz`.
    static func list(scanID: String) -> [RoomModelFile] {
        var models: [RoomModelFile] = []
        for url in ScanStore.shared.outputFiles(for: scanID) where url.pathExtension.lowercased() == "usdz" {
            let name = url.deletingPathExtension().lastPathComponent
            if name.hasPrefix("apartamento") {
                models.append(RoomModelFile(url: url, title: "Todos os cômodos", order: 0))
                continue
            }
            if name.hasPrefix("comodo-") {
                let parts = name.split(separator: "-")
                let number = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
                let parametric = name.hasSuffix("parametrico")
                let title = parametric ? "Cômodo \(number) (caixas)" : "Cômodo \(number)"
                // Cada cômodo ocupa duas posições: a versão "malha" antes da "caixas".
                models.append(RoomModelFile(url: url, title: title, order: number * 2 + (parametric ? 1 : 0)))
                continue
            }
            models.append(RoomModelFile(url: url, title: name, order: 1000))
        }
        return models.sorted { $0.order < $1.order }
    }
}

/// Dono da cena do modelo do cômodo. Métodos na thread principal.
final class RoomModelSceneController {
    let scene = SCNScene()
    private weak var view: SCNView?
    private let modelRoot = SCNNode()
    private let cameraNode = SCNNode()
    private var boundsMin = SIMD3<Float>(-1, 0, -1)
    private var boundsMax = SIMD3<Float>(1, 2.5, 1)

    init() {
        let camera = SCNCamera()
        camera.zNear = 0.02
        camera.zFar = 200
        camera.fieldOfView = 55
        cameraNode.camera = camera
        scene.rootNode.addChildNode(cameraNode)
        scene.rootNode.addChildNode(modelRoot)

        // Luz ambiente para as paredes não ficarem pretas no lado oposto ao da luz padrão.
        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.intensity = 450
        let ambientNode = SCNNode()
        ambientNode.light = ambient
        scene.rootNode.addChildNode(ambientNode)
    }

    func attach(_ view: SCNView) {
        self.view = view
        view.pointOfView = cameraNode
    }

    private var activeCamera: SCNNode {
        return view?.pointOfView ?? cameraNode
    }

    /// Troca o modelo mostrado. `loaded` é a cena lida do `.usdz`.
    func show(_ loaded: SCNScene) {
        for child in modelRoot.childNodes {
            child.removeFromParentNode()
        }
        // Os nós são movidos da cena lida para a nossa, que já tem câmera e luz.
        for child in loaded.rootNode.childNodes {
            child.removeFromParentNode()
            modelRoot.addChildNode(child)
        }
        // Quem olha de fora de um cômodo vê as paredes por trás: desenha os dois lados.
        modelRoot.enumerateHierarchy { node, _ in
            if let materials = node.geometry?.materials {
                for material in materials {
                    material.isDoubleSided = true
                }
            }
        }
        measureBounds()
        showView(top: false)
    }

    /// Caixa que envolve todas as geometrias do modelo, no mundo.
    private func measureBounds() {
        var lower = SIMD3<Float>(repeating: Float.greatestFiniteMagnitude)
        var upper = SIMD3<Float>(repeating: -Float.greatestFiniteMagnitude)
        var found = false
        modelRoot.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry else {
                return
            }
            let (localMin, localMax) = geometry.boundingBox
            let corners = [
                SIMD3<Float>(Float(localMin.x), Float(localMin.y), Float(localMin.z)),
                SIMD3<Float>(Float(localMax.x), Float(localMin.y), Float(localMin.z)),
                SIMD3<Float>(Float(localMin.x), Float(localMax.y), Float(localMin.z)),
                SIMD3<Float>(Float(localMin.x), Float(localMin.y), Float(localMax.z)),
                SIMD3<Float>(Float(localMax.x), Float(localMax.y), Float(localMin.z)),
                SIMD3<Float>(Float(localMax.x), Float(localMin.y), Float(localMax.z)),
                SIMD3<Float>(Float(localMin.x), Float(localMax.y), Float(localMax.z)),
                SIMD3<Float>(Float(localMax.x), Float(localMax.y), Float(localMax.z))
            ]
            let transform = node.simdWorldTransform
            for corner in corners {
                let world = transform * SIMD4<Float>(corner.x, corner.y, corner.z, 1)
                let point = SIMD3<Float>(world.x, world.y, world.z)
                if point.x.isFinite && point.y.isFinite && point.z.isFinite {
                    lower = simd_min(lower, point)
                    upper = simd_max(upper, point)
                    found = true
                }
            }
        }
        if found {
            boundsMin = lower
            boundsMax = upper
        }
    }

    /// Dimensões do modelo: largura (X) x comprimento (Z) x altura (Y), em metros.
    var dimensionsText: String {
        let extent = boundsMax - boundsMin
        return "\(FloorPlanSVG.formatMeters(extent.x)) × \(FloorPlanSVG.formatMeters(extent.z)) × \(FloorPlanSVG.formatMeters(extent.y)) m"
    }

    /// Vista de cima (como uma planta) ou vista 3D de canto.
    func showView(top: Bool) {
        guard let view = view else {
            return
        }
        let center = (boundsMin + boundsMax) / 2
        let radius = max(1, simd_length(boundsMax - boundsMin) / 2)
        let distance = radius * 2.3
        let node = activeCamera
        if top {
            node.simdPosition = center + SIMD3<Float>(0, distance, 0)
            node.simdLook(at: center, up: SIMD3<Float>(0, 0, -1), localFront: SIMD3<Float>(0, 0, -1))
        } else {
            let direction = simd_normalize(SIMD3<Float>(1, 0.9, 1.1))
            node.simdPosition = center + direction * distance
            node.simdLook(at: center, up: SIMD3<Float>(0, 1, 0), localFront: SIMD3<Float>(0, 0, -1))
        }
        view.defaultCameraController.target = SCNVector3(center.x, center.y, center.z)
    }
}

struct RoomModelSceneView: UIViewRepresentable {
    let controller: RoomModelSceneController

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        view.scene = controller.scene
        view.backgroundColor = UIColor(white: 0.07, alpha: 1)
        view.antialiasingMode = .multisampling4X
        view.autoenablesDefaultLighting = true
        // Girar, deslizar e aproximar com o dedo ou o Apple Pencil.
        view.allowsCameraControl = true
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.defaultCameraController.inertiaEnabled = true
        controller.attach(view)
        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
    }
}

/// Visualizador do modelo 3D de um item do RoomPlan, aberto pela Biblioteca.
struct RoomModelScreen: View {
    let scanID: String
    let scanName: String

    @State private var controller = RoomModelSceneController()
    @State private var models: [RoomModelFile] = []
    @State private var selected: RoomModelFile? = nil
    @State private var isLoading = false
    @State private var errorText: String? = nil
    @State private var dimensionsText = ""
    @State private var previewRequest: PreviewRequest? = nil
    @State private var shareRequest: ShareRequest? = nil

    var body: some View {
        ZStack {
            RoomModelSceneView(controller: controller)
                .ignoresSafeArea(edges: .bottom)

            if models.isEmpty && !isLoading {
                ContentUnavailableView("Nenhum modelo 3D",
                                       systemImage: "cube.transparent",
                                       description: Text("Este item não tem arquivos .usdz. Eles são gravados ao salvar uma captura na aba Cômodo."))
            } else {
                VStack(spacing: 10) {
                    if models.count > 1 {
                        modelPicker
                    }
                    Spacer()
                    if isLoading {
                        ProgressView("Abrindo o modelo...")
                            .padding(16)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    }
                    if let errorText = errorText {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .padding(12)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                    bottomBar
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
        }
        .navigationTitle(scanName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if models.isEmpty {
                models = RoomModelFile.list(scanID: scanID)
                if let first = models.first {
                    load(first)
                }
            }
        }
        .sheet(item: $previewRequest) { request in
            QuickLookPreview(url: request.url)
                .ignoresSafeArea()
        }
        .sheet(item: $shareRequest) { request in
            ActivityView(urls: request.urls)
                .presentationDetents([.medium, .large])
        }
    }

    private var modelPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(models) { model in
                    Button {
                        load(model)
                    } label: {
                        Text(model.title)
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 36)
                    }
                    .buttonStyle(.bordered)
                    .tint(selected == model ? Color.accentColor : Color.gray)
                    .hoverEffect(.highlight)
                    .disabled(isLoading)
                }
            }
            .padding(8)
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if !dimensionsText.isEmpty {
                VStack(spacing: 2) {
                    Text(dimensionsText)
                        .font(.callout.monospacedDigit())
                    Text("Largura × comprimento × altura · medidas aproximadas")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    actions
                }
                VStack(spacing: 8) {
                    actions
                }
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private var actions: some View {
        Button {
            controller.showView(top: false)
        } label: {
            Label("3D", systemImage: "cube")
                .frame(minHeight: 36)
        }
        .buttonStyle(.bordered)
        .hoverEffect(.lift)

        Button {
            controller.showView(top: true)
        } label: {
            Label("De cima", systemImage: "square.grid.3x3")
                .frame(minHeight: 36)
        }
        .buttonStyle(.bordered)
        .hoverEffect(.lift)

        Button {
            if let selected = selected {
                previewRequest = PreviewRequest(url: selected.url)
            }
        } label: {
            Label("Ver em AR", systemImage: "arkit")
                .frame(minHeight: 36)
        }
        .buttonStyle(.borderedProminent)
        .hoverEffect(.lift)
        .disabled(selected == nil)

        Button {
            if let selected = selected {
                shareRequest = ShareRequest(urls: [selected.url])
            }
        } label: {
            Label("Compartilhar", systemImage: "square.and.arrow.up")
                .frame(minHeight: 36)
        }
        .buttonStyle(.bordered)
        .hoverEffect(.lift)
        .disabled(selected == nil)
    }

    private func load(_ model: RoomModelFile) {
        if isLoading {
            return
        }
        isLoading = true
        errorText = nil
        selected = model
        let url = model.url
        // Ler o arquivo pode levar um instante: fora da thread principal.
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let loaded = try SCNScene(url: url, options: nil)
                DispatchQueue.main.async {
                    controller.show(loaded)
                    dimensionsText = controller.dimensionsText
                    isLoading = false
                    AppLog.info(.app, "Modelo do cômodo aberto: \(url.lastPathComponent) dimensões=\(dimensionsText)")
                }
            } catch {
                let text = error.localizedDescription
                AppLog.error(.app, "Falha ao abrir o modelo \(url.lastPathComponent): \(text)")
                DispatchQueue.main.async {
                    errorText = "Não foi possível abrir o modelo: \(text)"
                    isLoading = false
                }
            }
        }
    }
}
