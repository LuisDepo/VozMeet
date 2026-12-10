import SwiftUI

/// Aspecto de la v1: encabezado con marca y "100% local", barra lateral con botones grandes.
enum Section: String, CaseIterable, Identifiable {
    case processing = "En proceso"
    case newRecording = "Nueva grabación"
    case history = "Historial"
    case voices = "Perfiles de voz"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .processing: return "gearshape.fill"
        case .newRecording: return "plus"
        case .history: return "list.clipboard.fill"
        case .voices: return "person.2.fill"
        }
    }
}

struct AppHeader: View {
    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 7).fill(Color.blue).frame(width: 30, height: 30)
                .overlay(Image(systemName: "mic.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white))
            Text("VozMeet").font(.system(size: 20, weight: .bold))
            Text("v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0")")
                .font(.callout).foregroundStyle(.secondary).padding(.top, 4)
            Spacer()
            Label("100% local — tus grabaciones nunca salen de este Mac", systemImage: "checkmark.shield.fill")
                .font(.callout).foregroundStyle(.green)
            Text("by").font(.callout).foregroundStyle(.tertiary).padding(.leading, 12)
            CatLogo().stroke(.secondary, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                .frame(width: 20, height: 20)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.background)
    }
}

struct Sidebar: View {
    @Binding var section: Section
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Section.allCases) { s in
                Button { section = s } label: {
                    HStack(spacing: 12) {
                        Image(systemName: s.icon).frame(width: 22)
                            .foregroundStyle(section == s ? Color.white : iconColor(s))
                        Text(s.rawValue)
                        Spacer()
                    }
                    .font(.system(size: 14))
                    .foregroundStyle(section == s ? Color.white : Color.primary)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(section == s ? Color.blue : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(10)
        .frame(width: 210)
        .background(Color(nsColor: .windowBackgroundColor))
    }
    func iconColor(_ s: Section) -> Color {
        switch s {
        case .processing: return .gray
        case .newRecording: return .primary
        case .history: return .brown
        case .voices: return .indigo
        }
    }
}

struct PageTitle<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack {
            Text(title).font(.system(size: 24, weight: .bold))
            Spacer()
            trailing
        }
    }
}
extension PageTitle where Trailing == EmptyView {
    init(_ title: String) { self.title = title; trailing = EmptyView() }
}

/// Encabezado de sección dentro de una tarjeta: "COMPLETADAS (7)".
struct CardSectionHeader: View {
    let text: String
    var color: Color = .green
    var body: some View {
        Text(text.uppercased()).font(.system(size: 12, weight: .semibold)).kerning(1.2).foregroundStyle(color)
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
    }
}

struct Pill: View {
    let text: String
    var color: Color = .green
    var body: some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(color)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(color.opacity(0.12), in: Capsule())
    }
}

/// Logo del gato de la v1 (cat-logo.svg, 64×64).
struct CatLogo: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 64
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        for ear in [[(8, 28), (18, 4), (28, 28)], [(36, 28), (46, 4), (56, 28)]] {
            path.move(to: p(CGFloat(ear[0].0), CGFloat(ear[0].1)))
            for pt in ear.dropFirst() { path.addLine(to: p(CGFloat(pt.0), CGFloat(pt.1))) }
        }
        func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) {
            path.addEllipse(in: CGRect(x: rect.minX + (cx - rx) * s, y: rect.minY + (cy - ry) * s, width: 2 * rx * s, height: 2 * ry * s))
        }
        ellipse(32, 38, 22, 20); ellipse(22, 34, 4, 5); ellipse(42, 34, 4, 5)
        path.move(to: p(32, 42)); path.addLine(to: p(29, 46)); path.addLine(to: p(35, 46)); path.closeSubpath()
        path.move(to: p(29, 46)); path.addQuadCurve(to: p(24, 49), control: p(26, 50))
        path.move(to: p(35, 46)); path.addQuadCurve(to: p(40, 49), control: p(38, 50))
        for (a, b, c, d) in [(8, 43, 26, 43), (8, 47, 26, 46), (38, 43, 56, 43), (38, 46, 56, 47)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
            path.move(to: p(a, b)); path.addLine(to: p(c, d))
        }
        return path
    }
}
