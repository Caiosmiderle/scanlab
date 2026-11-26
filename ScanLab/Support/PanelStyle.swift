import SwiftUI

extension View {
    /// Fundo dos painéis que ficam por cima da câmera ou do modelo 3D.
    ///
    /// Só o material translúcido não bastava: em cima de uma cena clara (parede branca
    /// no modo caminhada, por exemplo) o painel ficava claro e o texto branco sumia.
    /// Uma camada preta semitransparente por baixo garante o contraste em qualquer cena.
    func scanPanel(cornerRadius: CGFloat) -> some View {
        return self
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.black.opacity(0.5))
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
            .environment(\.colorScheme, .dark)
    }
}
