// Training equipment marks. Uses SF Symbols where the equipment has a match.
// Original outlines share a 24 × 20 drawing area and inherit the system foreground.
// A mark is supplemental. The exercise's accessible name always identifies the variant.

import SwiftUI
import BulkheadHealth

nonisolated enum Equipment {
    case dumbbell, flat, incline, barbell, rack, stack, cable, pullup, body

    init?(_ exercise: StrengthExercise, in library: StrengthLibrary) {
        guard let variant = library.variant(exercise.variantID) else { return nil }
        switch variant.id {
        case "bench.incline.db": self = .incline
        case "bench.db": self = .flat
        case "bench.bar": self = .rack
        case "row.stack", "pulldown", "extension.stack": self = .cable
        case "pullup": self = .pullup
        default:
            switch variant.kind {
            case .dumbbell: self = .dumbbell
            case .barbell: self = .barbell
            case .bodyweight: self = .body
            case .stack, .assistance: self = .stack
            }
        }
    }

    var apple: String? {
        switch self {
        case .dumbbell: "dumbbell.fill"
        case .body: "figure.strengthtraining.functional"
        default: nil
        }
    }
}

struct TrainEquipmentGlyph: View {
    let kind: Equipment
    let width: CGFloat

    var body: some View {
        Group {
            if let name = kind.apple {
                Image(systemName: name).resizable().scaledToFit()
                    .frame(width: width * 0.94, height: width * 0.79)
            } else {
                ZStack {
                    TrainEquipmentDrawing(kind: kind).fill(.foreground)
                    if kind == .incline || kind == .flat {
                        Image(systemName: "dumbbell.fill")
                            .resizable().scaledToFit()
                            .frame(width: width * 0.56, height: width * 0.34)
                            .offset(x: kind == .incline ? width * 0.125 : 0, y: -width * 0.215)
                    }
                }
            }
        }
        .frame(width: width, height: width * 20 / 24)
        .accessibilityHidden(true)
    }
}

nonisolated struct TrainEquipmentDrawing: Shape {
    let kind: Equipment
    func path(in rect: CGRect) -> Path {
        var p = Path()
        func rectMark(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat = 0.85) {
            let shape = Path(roundedRect: CGRect(x:x,y:y,width:w,height:h), cornerRadius:r)
            p = p.isEmpty ? shape : p.union(shape)
        }
        func line(_ pairs: [(CGFloat,CGFloat)], _ weight: CGFloat = 2) {
            var l = Path()
            for (i,pair) in pairs.enumerated() {
                let v = CGPoint(x:pair.0,y:pair.1)
                if i == 0 { l.move(to:v) } else { l.addLine(to:v) }
            }
            let shape = l.strokedPath(.init(lineWidth:weight,lineCap:.round,lineJoin:.round))
            p = p.isEmpty ? shape : p.union(shape)
        }
        func bench(_ incline: Bool) {
            if incline {
                line([(2,5),(12,13),(21,13)],2.7)
                line([(6,8.5),(6,17)])
            } else {
                rectMark(1,11,22,3,1.5)
                rectMark(4,13,2,5)
            }
            rectMark(18,13,2,5)
        }
        switch kind {
        case .flat, .incline: bench(kind == .incline)
        case .barbell:
            rectMark(0,9,24,2.1)
            for x in [CGFloat(3.65),17.85] {rectMark(x,3.25,2.5,13.5,1.10)}
            for x in [CGFloat(0.4),21.7] {rectMark(x,6,1.9,8,0.90)}
        case .rack:
            rectMark(0,4.4,24,2.15)
            rectMark(2.8,0.4,3,9,1.35)
            rectMark(18.2,0.4,3,9,1.35)
            bench(false)
        case .stack:
            line([(3,18),(3,2),(15,2),(20,7),(20,10)],2.2)
            rectMark(1,17,20,2,1)
            rectMark(5.3,8,4.1,10.5,1)
            line([(12,7),(13.5,13),(19,13)],2.5)
            rectMark(14,13,2.2,5)
        case .cable:
            line([(7,9),(7,3),(18,3),(18,11)],2.15)
            rectMark(5.1,1.2,3.8,3.8,1.9)
            rectMark(16.1,1.2,3.8,3.8,1.9)
            for y in [CGFloat(8.6),12.4,16.2] {rectMark(1.1,y,11.7,2.7,1.1)}
            line([(14.5,13.3),(18,11),(21.5,13.3)],2.5)
        case .pullup:
            line([(1,5),(5,2.4),(19,2.4),(23,5)],2.6)
            line([(5,3),(5,10),(12,14),(19,10),(19,3)],1.95)
            rectMark(9.6,5.7,4.8,4.8,2.4)
            rectMark(10.3,13,3.4,6.6)
        default: break
        }
        return p.applying(.init(scaleX:rect.width/24,y:rect.height/20))
    }
}
