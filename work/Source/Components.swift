import SwiftUI

extension Color {
    static let brand = Color(red:0.17,green:0.37,blue:0.92)
    static let mintInk = Color(red:0.02,green:0.64,blue:0.59)
    static let lilac = Color(red:0.56,green:0.39,blue:0.90)
    static let inkBlue = Color(nsColor:NSColor(name:nil) { appearance in
        appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? NSColor(red:0.47,green:0.70,blue:1,alpha:1) : NSColor(red:0.12,green:0.32,blue:0.85,alpha:1)
    })
    static let panel = Color(nsColor:NSColor(name:nil) { appearance in
        appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? NSColor(white:0.146,alpha:1) : .white
    })
    static let canvas = Color(nsColor:NSColor(name:nil) { appearance in
        appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? NSColor(white:0.10,alpha:1) : NSColor(red:0.954,green:0.963,blue:0.98,alpha:1)
    })
}
extension View {
    func panel(_ radius: CGFloat = 17) -> some View {
        self.background(Color.panel,in:RoundedRectangle(cornerRadius:radius))
            .overlay(RoundedRectangle(cornerRadius:radius).strokeBorder(.primary.opacity(0.064),lineWidth:0.8))
            .shadow(color:.black.opacity(0.025),radius:3,y:2)
    }
    func digits(_ size: CGFloat = 13, weight: Font.Weight = .regular) -> some View {
        self.font(.system(size:size,weight:weight,design:.rounded).monospacedDigit())
    }
}

struct Orbit: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            for i in 0..<9 {
                let k = CGFloat(i)
                var p = Path()
                p.move(to:CGPoint(x:w*0.34+k*10,y:h+20))
                p.addCurve(to:CGPoint(x:w+20,y:12+k*6),
                    control1: CGPoint(x:w*0.74+k*8,y:h*0.97-k*2),
                    control2: CGPoint(x:w*0.77+k*4,y:18+k*7))
                context.stroke(p,with:.color(.white.opacity(i == 3 ? 0.52 : 0.16)),lineWidth:i == 3 ? 1.4 : 0.8)
                if i == 3 {
                    let point = p.trimmedPath(from:0,to:0.63).currentPoint ?? .zero
                    for (radius,opacity) in [(12.0,0.12),(7.5,0.25),(4.0,0.98)] {
                        context.fill(Path(ellipseIn:CGRect(x:point.x-radius,y:point.y-radius,width:radius*2,height:radius*2)),with:.color(.white.opacity(opacity)))
                    }
                }
            }
        }.accessibilityHidden(true)
    }
}
struct Tile: View {
    let icon: String
    let label: String
    let value: String
    let info: String
    var quota: QuotaUsage? = nil
    var accent = Color.inkBlue
    var featured = false
    var action: String?
    var tap: () -> Void = {}
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:8) {
                Image(systemName:icon).font(.system(size:14,weight:.semibold))
                    .foregroundStyle(featured ? Color.white : accent)
                    .frame(width:28,height:28).background((featured ? Color.white : accent).opacity(featured ? 0.17 : 0.10),in:Circle())
                Text(label).font(.system(size:14,weight:.medium))
                Spacer()
                if let action {
                    Button(action:tap) {
                        HStack(spacing:3) { Text(action); Image(systemName:"chevron.right").font(.system(size:9,weight:.semibold)) }
                            .font(.system(size:12,weight:.medium))
                            .foregroundStyle(featured ? Color.white.opacity(0.92) : Color.inkBlue)
                            .padding(.horizontal,8).frame(height:24)
                            .background(featured ? Color.white.opacity(0.16) : Color.clear, in:Capsule())
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            Spacer()
            Text(value).digits(value == "待同步" ? 25 : 34,weight:.semibold).lineLimit(1).minimumScaleFactor(0.55)
                .textSelection(.enabled).padding(.vertical,2)
            if let quota {
                VStack(alignment:.leading,spacing:5) {
                    Text(quota.summary)
                        .font(.system(size:12,weight:.medium)).monospacedDigit()
                        .foregroundStyle(featured ? Color.white.opacity(0.95) : .primary)
                        .lineLimit(1).minimumScaleFactor(0.78)
                    GeometryReader { geometry in
                        let w = max(0, geometry.size.width)
                        ZStack(alignment:.leading) {
                            Capsule().fill(featured ? Color.white.opacity(0.22) : Color.secondary.opacity(0.14))
                            if quota.usedFraction > 0 {
                                Capsule()
                                    .fill(quota.myEstimatedFraction != nil
                                        ? (featured ? Color.white.opacity(0.48) : accent.opacity(0.35))
                                        : (featured ? Color.white.opacity(0.92) : accent))
                                    .frame(width: w * quota.usedFraction)
                            }
                            if let mine = quota.myEstimatedFraction, mine > 0 {
                                Capsule()
                                    .fill(featured ? Color.white : accent)
                                    .frame(width: w * mine)
                            }
                        }
                        .clipShape(Capsule())
                    }
                    .frame(height:4)
                }
                .padding(.top,4)
            }
            Spacer()
            Text(info).font(.system(size:12)).foregroundStyle(featured ? Color.white.opacity(0.86) : Color.secondary)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(featured ? Color.white : .primary)
        .padding(.horizontal,20).padding(.vertical,15)
        .frame(maxWidth:.infinity,minHeight:156,maxHeight:156,alignment:.leading)
        .background {
            if featured {
                LinearGradient(colors:[Color(red:0.11,green:0.26,blue:0.78),Color(red:0.18,green:0.38,blue:0.94),Color(red:0.33,green:0.55,blue:1)], startPoint:.topLeading,endPoint:.bottomTrailing)
                    .overlay { Orbit() }.clipShape(RoundedRectangle(cornerRadius:17))
            }
        }.panel()
    }
}

struct CostSlice: Identifiable {
    let name: String
    let usd: Double
    let count: Int
    let color: Color
    var id: String { name }
}
func composition(_ amount: Amount) -> [CostSlice] {
    var values = [CostSlice(name:"普通输入",usd:amount.input,count:amount.tokens.input,color:.brand),
                  CostSlice(name:"缓存读取",usd:amount.read,count:amount.tokens.read,color:.mintInk),
                  CostSlice(name:"模型输出",usd:amount.output,count:amount.tokens.output,color:.lilac)]
    if amount.tokens.write > 0 { values.append(CostSlice(name:"缓存写入",usd:amount.write,count:amount.tokens.write,color:.orange)) }
    return values
}

struct Breakdown: View {
    let amount: Amount
    let prefs: Preferences
    var heading = "费用构成"
    var body: some View {
        let values = composition(amount)
        VStack(alignment:.leading,spacing:13) {
            HStack(spacing:22) {
                Text(heading).font(.system(size:14,weight:.semibold))
                Spacer(minLength:0)
                ForEach(values) { part in
                    HStack(spacing:6) {
                        Circle().fill(part.color).frame(width:8,height:8)
                        Text(part.name).font(.system(size:12)).foregroundStyle(.secondary)
                        Text(amount.hasPrice ? prefs.money(part.usd) : "—").digits(13,weight:.medium)
                    }.help("\(number(part.count)) Token  ·  \(amount.hasPrice ? prefs.money(part.usd,precise:true) : "待定价")")
                }
            }.lineLimit(1).minimumScaleFactor(0.75)
            GeometryReader { geometry in
                let visible = values.filter { $0.usd > 0 }
                let width = max(0,geometry.size.width - CGFloat(max(0,visible.count-1))*3)
                if amount.usd > 0 {
                    HStack(spacing:3) {
                        ForEach(visible) { part in
                            Rectangle().fill(part.color).frame(width:width * part.usd / amount.usd)
                                .help(part.name + "  " + (part.usd / amount.usd).formatted(.percent.precision(.fractionLength(1))))
                        }
                    }.clipShape(Capsule())
                } else { Capsule().fill(.secondary.opacity(0.12)) }
            }.frame(height:8)
        }
    }
}

struct ToolButton: View {
    let icon: String
    let label: String
    var active = false
    let action: () -> Void
    var body: some View {
        Button(action:action) {
            if active { ProgressView().controlSize(.small).frame(width:28,height:26) }
            else { Image(systemName:icon).font(.system(size:14,weight:.medium)).frame(width:28,height:26) }
        }.buttonStyle(.borderless).disabled(active).help(label).accessibilityLabel(label)
    }
}
