import SwiftUI

/// Everything Avela was asked to remember.
struct MemoryList: View {
    var memory = Memory.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Memory").font(.system(size: 24, weight: .bold))
            if memory.facts.isEmpty {
                Text("Say “remember that Sam means Sam Ortiz” or “always use Safari”.").foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
            } else if memory.facts.count > 8 {
                ScrollView { list }.frame(height: 330)
            } else { list }
            if memory.facts.count > 1 { Button("Delete all", action: memory.clear).buttonStyle(.bordered) }
        }
        .font(.system(size: 13))
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .windowMargins()
    }
    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(memory.facts) { fact in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(fact.text).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    Button { memory.remove(fact.id) } label: { Image(systemName: "trash").lightsUp().frame(width: 24, height: 20).contentShape(.rect) }
                        .buttonStyle(.lit).help("Delete").accessibilityLabel("Delete “\(fact.text)”")
                }
            }
        }
    }
}
