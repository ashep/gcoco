import AppKit
import GcocoCore
import SwiftUI

/// Maps work-area millimetres (Y up) to view points (Y down), fitting the
/// work area into the view.
struct Viewport {
    let scale: CGFloat
    /// View position of the work area's (0, 0) corner, at its bottom left.
    let origin: CGPoint

    init(size: CGSize, width: Double, height: Double, padding: CGFloat = 36) {
        let w = max(width, 1), h = max(height, 1)
        scale = max(min((size.width - 2 * padding) / w, (size.height - 2 * padding) / h), 0.01)
        origin = CGPoint(x: (size.width - w * scale) / 2, y: (size.height + h * scale) / 2)
    }

    func view(_ p: Point) -> CGPoint {
        CGPoint(x: origin.x + p.x * scale, y: origin.y - p.y * scale)
    }

    func mm(_ p: CGPoint) -> Point {
        Point(x: (p.x - origin.x) / scale, y: (origin.y - p.y) / scale)
    }

    func rect(_ b: BBox) -> CGRect {
        CGRect(x: origin.x + b.minX * scale, y: origin.y - b.maxY * scale,
               width: b.width * scale, height: b.height * scale)
    }

    /// Transform from a piece's own coordinates, shifted by `offset`, to view points.
    func transform(offset: Point) -> CGAffineTransform {
        CGAffineTransform(a: scale, b: 0, c: 0, d: -scale,
                          tx: origin.x + offset.x * scale, ty: origin.y - offset.y * scale)
    }
}

/// The current sheet: work area, grid and toolpaths. Pieces can be dragged
/// with the mouse, nudged with the arrow keys (Shift for 10 mm) and turned 90°
/// with R (Shift+R clockwise).
struct SheetCanvas: View {
    @Bindable var project: Project
    @State private var drag: DragState = .idle
    @FocusState private var focused: Bool

    enum DragState {
        case idle
        case empty
        /// `before` is the state when the drag started: the whole drag is one undo step.
        case piece(id: UUID, startOffset: Point, before: Project.Snapshot)
    }

    var body: some View {
        GeometryReader { geo in
            let vp = Viewport(size: geo.size, width: project.width, height: project.height)
            let scene = scene()
            // Drawing pieces with many curves takes a while, so it runs off the
            // main thread, from a value snapshot of what to draw.
            Canvas(rendersAsynchronously: true) { ctx, _ in Self.draw(&ctx, vp, scene) }
                .contentShape(Rectangle())
                .gesture(dragGesture(vp))
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            guard let id = project.selection else { return .ignored }
            let step = press.modifiers.contains(.shift) ? 10.0 : 1.0
            switch press.key {
            case .leftArrow: project.nudge(id, dx: -step, dy: 0)
            case .rightArrow: project.nudge(id, dx: step, dy: 0)
            case .upArrow: project.nudge(id, dx: 0, dy: step)
            default: project.nudge(id, dx: 0, dy: -step)
            }
            return .handled
        }
        // SwiftUI matches characters, not physical keys: on a Russian layout the R key types "к".
        .onKeyPress(characters: CharacterSet(charactersIn: "rRкК")) { press in
            // ⌘R and friends belong to the Piece menu.
            guard let id = project.selection, press.modifiers.isDisjoint(with: [.command, .option, .control])
            else { return .ignored }
            project.rotate(id, clockwise: press.characters == "R" || press.characters == "К")
            return .handled
        }
        .onDeleteCommand {
            if let id = project.selection { project.remove(id) }
        }
    }

    // MARK: - Interaction

    private func dragGesture(_ vp: Viewport) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if case .idle = drag {
                    // A number field being edited keeps the keyboard otherwise, and
                    // Backspace would then erase its text instead of the piece.
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    focused = true
                    if let hit = hitTest(vp.mm(v.startLocation), tolerance: 3 / vp.scale) {
                        project.select(hit.id)
                        drag = .piece(id: hit.id, startOffset: hit.offset, before: project.snapshot())
                    } else {
                        project.select(nil)
                        drag = .empty
                    }
                }
                if case .piece(let id, let start, _) = drag, let piece = project.piece(id) {
                    project.setOffset(id, dragged(start, by: v.translation, box: piece.box, vp))
                }
            }
            .onEnded { _ in
                if case .piece(_, _, let before) = drag { project.recordUndo(before) }
                drag = .idle
            }
    }

    /// Offset after dragging by `translation` (view points). The piece's corner
    /// snaps to multiples of `project.snap`; with snapping off, or with Option
    /// held, the piece moves freely in 0.1 mm steps. A click, or a drag back to
    /// where it started, leaves the offset exactly as it was, so packed pieces
    /// never shift by accident.
    private func dragged(_ start: Point, by translation: CGSize, box: BBox, _ vp: Viewport) -> Point {
        guard hypot(translation.width, translation.height) >= 2 else { return start }
        let delta = Point(x: translation.width / vp.scale, y: -translation.height / vp.scale)
        let snap = project.snap
        if snap <= 0 || NSEvent.modifierFlags.contains(.option) {
            return start + Point(x: (delta.x * 10).rounded() / 10, y: (delta.y * 10).rounded() / 10)
        }
        let corner = Point(x: box.minX, y: box.minY) + start + delta
        let snapped = Point(x: (corner.x / snap).rounded() * snap, y: (corner.y / snap).rounded() * snap)
        return snapped - Point(x: box.minX, y: box.minY)
    }

    /// Topmost piece whose bounding box contains `p`; the selected piece is on top.
    private func hitTest(_ p: Point, tolerance: Double) -> SheetItem? {
        drawOrder().reversed().first { item in
            guard let piece = project.piece(item.id) else { return false }
            let b = piece.box.offset(by: item.offset)
            return p.x >= b.minX - tolerance && p.x <= b.maxX + tolerance &&
                p.y >= b.minY - tolerance && p.y <= b.maxY + tolerance
        }
    }

    private func drawOrder() -> [SheetItem] {
        let items = project.currentItems
        return items.filter { $0.id != project.selection } + items.filter { $0.id == project.selection }
    }

    // MARK: - Drawing

    /// What the canvas draws, taken from `project` on the main thread.
    struct Scene {
        struct Item {
            var name: String
            /// Bounding box in work-area millimetres.
            var box: BBox
            /// Maps the cached toolpath (program coordinates, unrotated) to work-area millimetres.
            var transform: CGAffineTransform
            /// Nil while it is being built: only the frame is drawn.
            var path: Path?
            var color: Color
            var selected: Bool
            var problem: Bool
            /// Not cut: drawn faded and grey.
            var disabled: Bool
        }
        var width: Double
        var height: Double
        var items: [Item]
    }

    private func scene() -> Scene {
        // Reading it here makes the canvas redraw when a toolpath built in the background is ready.
        _ = project.builtPaths
        let issues = project.issues(onSheet: project.currentSheet)
        let items = drawOrder().compactMap { item -> Scene.Item? in
            guard let piece = project.piece(item.id) else { return nil }
            return Scene.Item(
                name: piece.name,
                box: piece.box.offset(by: item.offset),
                transform: piece.rotation.transform
                    .concatenating(CGAffineTransform(translationX: item.offset.x, y: item.offset.y)),
                path: project.toolpath(for: item.id)?.cut,
                color: Palette.color(project.colorSlots[item.id]),
                selected: item.id == project.selection,
                problem: !(issues[item.id] ?? []).isEmpty,
                disabled: item.disabled)
        }
        return Scene(width: project.width, height: project.height, items: items)
    }

    private static func draw(_ ctx: inout GraphicsContext, _ vp: Viewport, _ scene: Scene) {
        let area = vp.rect(BBox(minX: 0, minY: 0, maxX: scene.width, maxY: scene.height))
        ctx.fill(Path(area), with: .color(Color(nsColor: .textBackgroundColor)))
        drawGrid(&ctx, vp, area, scene)
        ctx.stroke(Path(area), with: .color(.secondary), lineWidth: 1)
        drawLabels(&ctx, area, scene)

        for item in scene.items {
            let color = item.disabled ? Color.secondary.opacity(0.45) : item.color
            let selected = item.selected, problem = item.problem
            let box = vp.rect(item.box)
            let frame = Path(box.insetBy(dx: -0.5, dy: -0.5))

            if problem {
                ctx.fill(frame, with: .color(.red.opacity(0.12)))
            } else if selected {
                ctx.fill(frame, with: .color(color.opacity(0.10)))
            }

            if let path = item.path {
                var placed = ctx
                placed.concatenate(item.transform.concatenating(vp.transform(offset: Point(x: 0, y: 0))))
                placed.stroke(path, with: .color(color), lineWidth: (selected ? 1.6 : 1.1) / vp.scale)
            }

            ctx.stroke(frame, with: .color(problem ? .red : color.opacity(selected ? 0.9 : 0.45)),
                       style: StrokeStyle(lineWidth: selected || problem ? 1.5 : 1, dash: selected ? [] : [4, 3]))

            if box.width > 48 && box.height > 18 {
                let label = Text(item.name).font(.caption.weight(.medium)).foregroundStyle(problem ? .red : color)
                var clipped = ctx
                clipped.clip(to: Path(box))
                clipped.draw(label, at: CGPoint(x: box.minX + 4, y: box.minY + 3), anchor: .topLeading)
            }
        }
    }

    private static func drawGrid(_ ctx: inout GraphicsContext, _ vp: Viewport, _ area: CGRect, _ scene: Scene) {
        let minor: Double = 10 * vp.scale >= 6 ? 10 : 50
        var minorPath = Path(), majorPath = Path()
        var x = minor
        while x < scene.width {
            let vx = vp.view(Point(x: x, y: 0)).x
            var p = x.truncatingRemainder(dividingBy: 50) == 0 ? majorPath : minorPath
            p.move(to: CGPoint(x: vx, y: area.minY))
            p.addLine(to: CGPoint(x: vx, y: area.maxY))
            if x.truncatingRemainder(dividingBy: 50) == 0 { majorPath = p } else { minorPath = p }
            x += minor
        }
        var y = minor
        while y < scene.height {
            let vy = vp.view(Point(x: 0, y: y)).y
            var p = y.truncatingRemainder(dividingBy: 50) == 0 ? majorPath : minorPath
            p.move(to: CGPoint(x: area.minX, y: vy))
            p.addLine(to: CGPoint(x: area.maxX, y: vy))
            if y.truncatingRemainder(dividingBy: 50) == 0 { majorPath = p } else { minorPath = p }
            y += minor
        }
        ctx.stroke(minorPath, with: .color(.secondary.opacity(0.12)), lineWidth: 0.5)
        ctx.stroke(majorPath, with: .color(.secondary.opacity(0.3)), lineWidth: 0.5)
    }

    private static func drawLabels(_ ctx: inout GraphicsContext, _ area: CGRect, _ scene: Scene) {
        let style = Font.caption.monospacedDigit()
        ctx.draw(Text("0,0").font(style).foregroundStyle(.secondary),
                 at: CGPoint(x: area.minX - 4, y: area.maxY + 4), anchor: .topTrailing)
        ctx.draw(Text("\(format(scene.width)) mm").font(style).foregroundStyle(.secondary),
                 at: CGPoint(x: area.midX, y: area.maxY + 6), anchor: .top)
        var rotated = ctx
        rotated.translateBy(x: area.minX - 6, y: area.midY)
        rotated.rotate(by: .degrees(-90))
        rotated.draw(Text("\(format(scene.height)) mm").font(style).foregroundStyle(.secondary),
                     at: .zero, anchor: .bottom)
    }
}

func format(_ v: Double, digits: Int = 1) -> String {
    v.formatted(.number.precision(.fractionLength(0...digits)))
}
