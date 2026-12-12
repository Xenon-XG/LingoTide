import SwiftUI

enum Palette {
    static let ink = Color(red:0.04,green:0.18,blue:0.21)
    static let sea = Color(red:0.015,green:0.38,blue:0.37)
    static let foam = Color(red:0.53,green:0.96,blue:0.84)
    static let accent = Color(uiColor: UIColor { style in
        style.userInterfaceStyle == .dark ? UIColor(red:0.39,green:0.91,blue:0.80,alpha:1) :
            UIColor(red:0.01,green:0.39,blue:0.37,alpha:1)
    })
    static let canvas = Color(uiColor: UIColor { style in
        style.userInterfaceStyle == .dark ? UIColor(red:0.048,green:0.081,blue:0.095,alpha:1) :
            UIColor(red:0.95,green:0.965,blue:0.963,alpha:1)
    })
    static let surface = Color(uiColor: UIColor { style in
        style.userInterfaceStyle == .dark ? UIColor(red:0.087,green:0.135,blue:0.147,alpha:1) : .white
    })
    static let warm = Color(uiColor: UIColor { style in
        style.userInterfaceStyle == .dark ? UIColor(red:1,green:0.8,blue:0.45,alpha:1) :
            UIColor(red:0.54,green:0.28,blue:0.02,alpha:1)
    })
}

struct BrandMark: View {
    var body: some View {
        GeometryReader { proxy in
            let d = min(proxy.size.width,proxy.size.height)
            ZStack {
                RoundedRectangle(cornerRadius: d*0.28,style:.continuous)
                    .fill(LinearGradient(colors: [Palette.sea,Palette.ink],startPoint:.topLeading,endPoint:.bottomTrailing))
                HStack(spacing: d*0.054) {
                    ForEach(Array([0.22,0.44,0.61,0.40,0.23].enumerated()),id:\.offset) { index,height in
                        Capsule().fill(index < 3 ? Color.white : Palette.foam)
                            .frame(width: d*0.078,height: d*CGFloat(height))
                    }
                }
            }.frame(width:d,height:d)
        }.accessibilityHidden(true)
    }
}

struct WaveTrace: View {
    var body: some View {
        Canvas { context,size in
            let w = Double(size.width), h = Double(size.height)
            for band in 0..<15 {
                var path = Path()
                for step in 0...132 {
                    let t = Double(step)/132
                    let envelope = sin(t * .pi)
                    let phase = Double(band)/14
                    let y = h*(0.54+0.11*cos(5*t+phase) +
                        envelope*(0.25*sin(9*t+phase*3)+0.13*cos(14*t-phase*2)))
                    let p = CGPoint(x: t*w,y: y)
                    if step == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                context.stroke(path,with: .color(Palette.foam.opacity(0.16+Double(band)*0.023)),lineWidth: 0.9)
            }
        }.accessibilityHidden(true)
    }
}

struct Surface<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment:.leading,spacing:16) { content }
            .frame(maxWidth:.infinity,alignment:.leading).padding(18)
            .background(Palette.surface,in: RoundedRectangle(cornerRadius: 22,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:22,style:.continuous).stroke(.primary.opacity(0.045),lineWidth:1))
    }
}
struct PrimaryStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var destructive = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).multilineTextAlignment(.center)
            .frame(maxWidth:.infinity,minHeight: 30).padding(.vertical,13).padding(.horizontal,14)
            .foregroundStyle(.white)
            .background(enabled ? (destructive ? Color(red:0.72,green:0.18,blue:0.18) : Palette.sea) : .gray.opacity(0.64),
                        in: RoundedRectangle(cornerRadius:18,style:.continuous))
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.83 : 1)
    }
}
struct ToolButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size:18,weight:.semibold))
                .foregroundStyle(.primary).frame(width:44,height:44)
                .background(Palette.surface,in:Circle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }
}
struct StatePill: View {
    let text: String
    var color: Color = Palette.accent
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width:7,height:7)
            Text(text).font(.caption.weight(.semibold)).fixedSize(horizontal:false,vertical:true)
        }.foregroundStyle(color).padding(.horizontal,10).padding(.vertical,7)
            .background(color.opacity(0.11),in: Capsule())
            .accessibilityElement(children: .combine)
    }
}
struct Notice: View {
    let message: String
    var body: some View {
        Label(message,systemImage:"exclamationmark.circle.fill")
            .font(.callout).fixedSize(horizontal:false,vertical:true)
            .foregroundStyle(Palette.warm).frame(maxWidth:.infinity,alignment:.leading).padding(14)
            .background(Palette.warm.opacity(0.09),in:RoundedRectangle(cornerRadius:16))
    }
}
struct BottomBar<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(spacing:10) { content }
            .frame(maxWidth:.infinity).padding(.horizontal,20).padding(.top,13).padding(.bottom,10)
            .background(.regularMaterial).overlay(alignment: .top) { Divider() }
    }
}
struct RowTitle: View {
    let icon: String
    let title: String
    let detail: String
    var body: some View {
        HStack(alignment:.center,spacing:13) {
            Image(systemName: icon).font(.title3.weight(.medium))
                .foregroundStyle(Palette.accent).frame(width:42,height:42)
                .background(Palette.accent.opacity(0.10),in: RoundedRectangle(cornerRadius:13))
            VStack(alignment:.leading,spacing:5) {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(.primary)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }.accessibilityElement(children:.combine)
    }
}
func megabytes(_ n: Int64) -> String { String(format: "%.1f MB",Double(n)/1_000_000) }
