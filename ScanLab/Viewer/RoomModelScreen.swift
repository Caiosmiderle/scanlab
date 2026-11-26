import SwiftUI
import SceneKit
import UIKit
import QuickLook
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

/// Tipo de superfície do modelo do RoomPlan, deduzido pelo nome do nó no arquivo.
enum RoomSurfaceKind: CaseIterable {
    case wall
    case floor
    case door
    case window
    case furniture
    case other

    var title: String {
        switch self {
        case .wall: return "Parede"
        case .floor: return "Piso"
        case .door: return "Porta"
        case .window: return "Janela"
        case .furniture: return "Móveis"
        case .other: return "Outros"
        }
    }

    var color: UIColor {
        switch self {
        case .wall: return UIColor(red: 0.90, green: 0.88, blue: 0.84, alpha: 1)
        case .floor: return UIColor(red: 0.60, green: 0.47, blue: 0.35, alpha: 1)
        case .door: return UIColor(red: 0.74, green: 0.42, blue: 0.16, alpha: 1)
        case .window: return UIColor(red: 0.42, green: 0.66, blue: 0.88, alpha: 1)
        case .furniture: return UIColor(red: 0.45, green: 0.53, blue: 0.62, alpha: 1)
        case .other: return UIColor(red: 0.78, green: 0.78, blue: 0.78, alpha: 1)
        }
    }

    /// Palavras que aparecem nos nomes dos nós exportados pelo RoomPlan
    /// (por exemplo "Wall3", "Floor0", "Door1", "Storage2").
    static func kind(forName name: String) -> RoomSurfaceKind? {
        let lower = name.lowercased()
        if lower.contains("wall") {
            return .wall
        }
        if lower.contains("floor") {
            return .floor
        }
        if lower.contains("door") {
            return .door
        }
        if lower.contains("window") {
            return .window
        }
        let furnitureWords = ["storage", "table", "chair", "sofa", "bed", "refrigerator", "stove", "oven",
                              "sink", "toilet", "bathtub", "dishwasher", "washer", "dryer", "fireplace",
                              "television", "stairs", "object"]
        for word in furnitureWords where lower.contains(word) {
            return .furniture
        }
        return nil
    }
}

/// Dono da cena do modelo do cômodo. Métodos na thread principal.
final class RoomModelSceneController {
    let scene = SCNScene()
    private weak var view: SCNView?
    private let modelRoot = SCNNode()
    private let cameraNode = SCNNode()
    private let keyLightNode = SCNNode()
    private var boundsMin = SIMD3<Float>(-1, 0, -1)
    private var boundsMax = SIMD3<Float>(1, 2.5, 1)

    /// Tipos de superfície encontrados no último modelo (para a legenda).
    private(set) var foundKinds: [RoomSurfaceKind] = []

    /// Campo de visão vertical da câmera, em graus.
    private static let fieldOfView: Float = 55

    init() {
        let camera = SCNCamera()
        camera.zNear = 0.02
        camera.zFar = 200
        camera.fieldOfView = CGFloat(RoomModelSceneController.fieldOfView)
        // Escurece cantos e encontros entre parede e piso (oclusão de ambiente na tela).
        // É o que mais ajuda a ler o volume de um modelo todo claro.
        camera.screenSpaceAmbientOcclusionIntensity = 1.4
        camera.screenSpaceAmbientOcclusionRadius = 0.35
        cameraNode.camera = camera
        scene.rootNode.addChildNode(cameraNode)
        scene.rootNode.addChildNode(modelRoot)

        // Iluminação de "fim de tarde": uma luz forte vinda de cima e de lado, com sombra,
        // mais uma luz fraca do lado oposto e uma luz ambiente baixa. Faces viradas para
        // lados diferentes ficam com tons diferentes, e as paredes projetam sombra no piso.
        let key = SCNLight()
        key.type = .directional
        key.intensity = 950
        key.castsShadow = true
        key.shadowMode = .deferred
        key.shadowSampleCount = 8
        key.shadowRadius = 4
        key.shadowColor = UIColor(white: 0, alpha: 0.45)
        key.automaticallyAdjustsShadowProjection = true
        keyLightNode.light = key
        keyLightNode.simdEulerAngles = SIMD3<Float>(-1.0, 0.6, 0)
        scene.rootNode.addChildNode(keyLightNode)

        let fill = SCNLight()
        fill.type = .directional
        fill.intensity = 280
        let fillNode = SCNNode()
        fillNode.light = fill
        fillNode.simdEulerAngles = SIMD3<Float>(-0.5, -2.4, 0)
        scene.rootNode.addChildNode(fillNode)

        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.intensity = 220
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
        modelRoot.simdOrientation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        // Os nós são movidos da cena lida para a nossa, que já tem câmera e luzes.
        for child in loaded.rootNode.childNodes {
            child.removeFromParentNode()
            modelRoot.addChildNode(child)
        }
        paintByKind()
        // Gira o modelo para as paredes ficarem paralelas aos eixos: visto de cima ele
        // aparece "reto", e a caixa de dimensões mede as paredes, não a diagonal.
        alignAngle = wallAngle()
        modelRoot.simdOrientation = simd_quatf(angle: alignAngle, axis: SIMD3<Float>(0, 1, 0))
        measureBounds()
        showView(top: false)
    }

    /// Giro aplicado no último modelo, em radianos (vai para o log).
    private(set) var alignAngle: Float = 0

    /// Tipo da superfície de um nó, pelo nome dele ou de um nó acima.
    private func surfaceKind(of node: SCNNode) -> RoomSurfaceKind? {
        var current: SCNNode? = node
        while let candidate = current, candidate !== modelRoot {
            if let name = candidate.name, let kind = RoomSurfaceKind.kind(forName: name) {
                return kind
            }
            current = candidate.parent
        }
        return nil
    }

    /// Ângulo das paredes do modelo, a partir das normais gravadas no arquivo.
    /// Usa as superfícies reconhecidas como parede; sem nenhuma, usa tudo que é vertical.
    private func wallAngle() -> Float {
        var wallDirections: [SIMD2<Float>] = []
        var otherDirections: [SIMD2<Float>] = []
        modelRoot.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry else {
                return
            }
            let directions = RoomModelSceneController.horizontalNormals(of: geometry, transform: node.simdWorldTransform, limit: 400)
            if surfaceKind(of: node) == .wall {
                wallDirections.append(contentsOf: directions)
            } else {
                otherDirections.append(contentsOf: directions)
            }
        }
        let directions = wallDirections.isEmpty ? otherDirections : wallDirections
        return PlanAlignment.angle(directions: directions, weights: [Float](repeating: 1, count: directions.count))
    }

    /// Direções horizontais (x, z) das normais quase horizontais de uma geometria, no mundo.
    /// Lê no máximo `limit` normais por geometria.
    private static func horizontalNormals(of geometry: SCNGeometry, transform: simd_float4x4, limit: Int) -> [SIMD2<Float>] {
        guard let source = geometry.sources(for: .normal).first,
              source.usesFloatComponents,
              source.bytesPerComponent == 4,
              source.componentsPerVector >= 3 else {
            return []
        }
        let count = source.vectorCount
        let stride = source.dataStride > 0 ? source.dataStride : 12
        let offset = source.dataOffset
        let step = max(1, count / max(1, limit))
        var result: [SIMD2<Float>] = []
        source.data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else {
                return
            }
            var index = 0
            while index < count {
                let start = offset + index * stride
                if start + 12 > raw.count {
                    break
                }
                // Cópia byte a byte: o buffer não tem alinhamento garantido.
                var x: Float = 0
                var y: Float = 0
                var z: Float = 0
                memcpy(&x, base + start, 4)
                memcpy(&y, base + start + 4, 4)
                memcpy(&z, base + start + 8, 4)
                // Normal é direção: entra com w = 0 para a translação não somar.
                let rotated = transform * SIMD4<Float>(x, y, z, 0)
                let world = SIMD3<Float>(rotated.x, rotated.y, rotated.z)
                let length = simd_length(world)
                if length.isFinite && length > 1e-6 {
                    let unit = world / length
                    if abs(unit.y) < 0.35 {
                        result.append(SIMD2<Float>(unit.x, unit.z))
                    }
                }
                index += step
            }
        }
        return result
    }

    /// Pinta cada superfície pela cor do seu tipo e troca o material por um que reage à luz.
    /// O tipo vem do nome do nó ou de um dos nós acima dele no arquivo.
    private func paintByKind() {
        var kinds: Set<String> = []
        var names: [String] = []
        modelRoot.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry else {
                return
            }
            if let name = node.name, names.count < 25, !names.contains(name) {
                names.append(name)
            }
            let resolved = surfaceKind(of: node) ?? .other
            kinds.insert(resolved.title)

            var materials: [SCNMaterial] = []
            for _ in 0..<max(1, geometry.materials.count) {
                let material = SCNMaterial()
                material.diffuse.contents = resolved.color
                material.lightingModel = .lambert
                material.isDoubleSided = true
                if resolved == .window {
                    material.transparency = 0.55
                }
                materials.append(material)
            }
            geometry.materials = materials
        }
        foundKinds = RoomSurfaceKind.allCases.filter { kinds.contains($0.title) }
        // Os nomes vão para o log para dar para ajustar as palavras se algum tipo não for reconhecido.
        AppLog.info(.app, "Modelo do cômodo: tipos=\(foundKinds.map { $0.title }.joined(separator: ",")) nomes=\(names.joined(separator: ","))")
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
    ///
    /// A distância da câmera é calculada para o modelo caber na tela inteira, olhando o
    /// campo de visão na vertical e na horizontal. Com o iPhone em pé a tela é estreita, e
    /// é a largura que limita; antes o modelo ficava cortado dos lados.
    func showView(top: Bool) {
        guard let view = view else {
            return
        }
        let center = (boundsMin + boundsMax) / 2
        let radius = max(0.5, simd_length(boundsMax - boundsMin) / 2)

        let width = Float(max(1, view.bounds.width))
        let height = Float(max(1, view.bounds.height))
        let verticalHalf = RoomModelSceneController.fieldOfView * Float.pi / 180 / 2
        let horizontalHalf = atan(tan(verticalHalf) * width / height)
        let limitingHalf = min(verticalHalf, horizontalHalf)
        // Distância em que uma esfera de raio `radius` encosta nas bordas, com folga de 10%.
        let distance = radius / sin(limitingHalf) * 1.1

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
        // Sem a luz automática: ela ilumina tudo de frente e achata o modelo. As luzes
        // ficam por conta do controlador.
        view.autoenablesDefaultLighting = false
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

    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var controller = RoomModelSceneController()
    @State private var models: [RoomModelFile] = []
    @State private var selected: RoomModelFile? = nil
    @State private var isLoading = false
    @State private var errorText: String? = nil
    @State private var dimensionsText = ""
    @State private var legend: [RoomSurfaceKind] = []
    @State private var previewRequest: PreviewRequest? = nil
    @State private var shareRequest: ShareRequest? = nil

    /// iPhone em pé: largura compacta. Botões só com ícone e painel enxuto.
    private var isCompact: Bool {
        return sizeClass == .compact
    }

    var body: some View {
        ZStack {
            RoomModelSceneView(controller: controller)
                .ignoresSafeArea(edges: .bottom)

            if models.isEmpty && !isLoading {
                ContentUnavailableView("Nenhum modelo 3D",
                                       systemImage: "cube.transparent",
                                       description: Text("Este item não tem arquivos .usdz. Eles são gravados ao salvar uma captura na aba Cômodo."))
            } else {
                VStack(spacing: 8) {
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
                .padding(.horizontal, isCompact ? 8 : 16)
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
        // Quick Look em tela cheia, com o botão "OK" do sistema para sair do AR.
        .quickLookPreview(PreviewRequest.urlBinding($previewRequest))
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
                            .font(isCompact ? .footnote.weight(.medium) : .callout.weight(.medium))
                            .padding(.horizontal, isCompact ? 8 : 12)
                            .frame(minHeight: 34)
                    }
                    .buttonStyle(.bordered)
                    .tint(selected == model ? Color.accentColor : Color.gray)
                    .hoverEffect(.highlight)
                    .disabled(isLoading)
                }
            }
            .padding(6)
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private var bottomBar: some View {
        VStack(spacing: 6) {
            if !dimensionsText.isEmpty {
                Text(dimensionsText)
                    .font((isCompact ? Font.footnote : Font.callout).monospacedDigit())
                if !isCompact {
                    Text("Largura × comprimento × altura · medidas aproximadas")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if !legend.isEmpty {
                legendRow
            }
            HStack(spacing: isCompact ? 6 : 10) {
                actionButton("3D", icon: "cube", prominent: false) {
                    controller.showView(top: false)
                }
                actionButton("De cima", icon: "square.grid.3x3", prominent: false) {
                    controller.showView(top: true)
                }
                actionButton("Ver em AR", icon: "arkit", prominent: true) {
                    if let selected = selected {
                        previewRequest = PreviewRequest(url: selected.url)
                    }
                }
                .disabled(selected == nil)
                actionButton("Compartilhar", icon: "square.and.arrow.up", prominent: false) {
                    if let selected = selected {
                        shareRequest = ShareRequest(urls: [selected.url])
                    }
                }
                .disabled(selected == nil)
            }
        }
        .padding(isCompact ? 8 : 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var legendRow: some View {
        HStack(spacing: isCompact ? 8 : 12) {
            ForEach(legend, id: \.title) { kind in
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color(kind.color))
                        .frame(width: 9, height: 9)
                    Text(kind.title)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// No iPhone em pé o botão mostra só o ícone; o nome continua para leitores de tela.
    @ViewBuilder
    private func actionButton(_ title: String, icon: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        let label = Label(title, systemImage: icon)
            .labelStyle(AdaptiveLabelStyle(iconOnly: isCompact))
            .frame(minWidth: isCompact ? 44 : nil, minHeight: isCompact ? 40 : 36)
        if prominent {
            Button(action: action) {
                label
            }
            .buttonStyle(.borderedProminent)
            .hoverEffect(.lift)
            .accessibilityLabel(title)
        } else {
            Button(action: action) {
                label
            }
            .buttonStyle(.bordered)
            .hoverEffect(.lift)
            .accessibilityLabel(title)
        }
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
                    legend = controller.foundKinds
                    isLoading = false
                    AppLog.info(.app, "Modelo do cômodo aberto: \(url.lastPathComponent) dimensões=\(dimensionsText) alinhamento=\(String(format: "%.1f", controller.alignAngle * 180 / Float.pi)) graus")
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

/// Mostra ícone e texto, ou só o ícone.
struct AdaptiveLabelStyle: LabelStyle {
    let iconOnly: Bool

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            configuration.icon
        } else {
            HStack(spacing: 6) {
                configuration.icon
                configuration.title
            }
        }
    }
}
