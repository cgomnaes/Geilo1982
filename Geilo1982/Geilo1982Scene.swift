//
//  Geilo1982Scene.swift
//  Geilo1982
//
//  Norges Røde Kors RAY T6 (1980) – yellow playfield knipsekasse recreation.
//  ──────────────────────────────────────────────────────────────────────────
//  LAYOUT (bottom → top):
//      Coin return    ~ y 0.00 – 0.05
//      V-funnel       ~ y 0.05 – 0.18 (catches losing coins)
//      Pin field      ~ y 0.18 – 0.58 (dense brass pin grid)
//      Slot row       ~ y 0.58 – 0.78 (winning cups with dividers)
//      Open arc area  ~ y 0.78 – 0.92 (where flicked coin sails)
//      Top ceiling    ~ y 0.92 – 0.96
//
//  GAMEPLAY:
//      Coin stays on the launch platform. Drag down-right to aim; dotted
//      arc shows the flight path. Release — coin launches up-left in a
//      parabola over the slots and drops into a cup.
//

import Combine
import SpriteKit
import UIKit

// MARK: - Physics Categories

private enum Cat {
    static let coin: UInt32 = 0x1 << 0
    static let pin:  UInt32 = 0x1 << 1
    static let slot: UInt32 = 0x1 << 2
    static let wall: UInt32 = 0x1 << 3
    static let loss: UInt32 = 0x1 << 4
}

// MARK: - Score Model

final class GameScoreModel: ObservableObject {
    @Published var score: Int = 0
    @Published var lastResult: String = ""
    func addPayout(_ kr: Int) { score += kr; lastResult = "+\(kr) kr" }
    func coinLost()           { lastResult = "Tapt" }
}

// MARK: - Scene

final class Geilo1982Scene: SKScene, SKPhysicsContactDelegate {

    weak var scoreModel: GameScoreModel?

    // Authentic Ray T6 layout: 9 cups, with BONUS on the outer edges and the jackpot 10:00 in the middle.
    private let slotValues = [20, 5, 3, 2, 10, 2, 3, 5, 20]
    private let slotLabels = ["BONUS", "5:00", "3:00", "2:00", "10:00", "2:00", "3:00", "5:00", "BONUS"]

    // Geometry (recomputed per rebuild)
    private var playLeft:   CGFloat = 0
    private var playRight:       CGFloat = 0
    private var launchAnchor:    CGPoint = .zero
    private var coinRadius:      CGFloat = 10
    private var maxPullDistance: CGFloat = 80
    private var launchSpeedScale: CGFloat = 5
    private var maxLaunchSpeed:  CGFloat = 800

    // Coin & slingshot touch state
    private var activeCoin:      SKSpriteNode?
    private var isDragging       = false
    private var pullFingerPoint: CGPoint = .zero   // clamped drag point (coin stays on seat)
    private var aimedLaunchVelocity: CGVector = .zero
    private var pullLine:        SKShapeNode?
    private var trajectoryDots:  [SKShapeNode] = []
    private var coinInPlay      = false
    private var coinLaunchTime: TimeInterval = 0
    private var lastClinkTime:  TimeInterval = 0

    // Audio / haptics
    private let impact = UIImpactFeedbackGenerator(style: .heavy)
    private lazy var sndPayout = SKAction.playSoundFileNamed("payout.mp3", waitForCompletion: false)
    private lazy var sndClink  = SKAction.playSoundFileNamed("clink.mp3",  waitForCompletion: false)
    private lazy var sndFlick  = SKAction.playSoundFileNamed("flick.mp3",  waitForCompletion: false)

    // Pre-baked textures (regenerated per rebuild)
    private var pinTexture:  SKTexture?
    private var coinTexture: SKTexture?

    // MARK: Init

    override init(size: CGSize) {
        super.init(size: size)
        scaleMode = .resizeFill
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Lifecycle

    override func didMove(to view: SKView) {
        super.didMove(to: view)
        physicsWorld.gravity = CGVector(dx: 0, dy: -9)  // overridden in rebuild()
        physicsWorld.contactDelegate = self
        impact.prepare()

        let sz = view.bounds.size
        if sz.width > 10, sz.height > 10 { rebuild(for: sz) }
    }

    func rebuild(for newSize: CGSize) {
        removeAllChildren()
        size = newSize
        physicsWorld.contactDelegate = self
        // Gravity tuned for visible parabolic arcs (not so strong the coin never rises).
        let minDim = min(newSize.width, newSize.height) * 0.92
        physicsWorld.gravity = CGVector(dx: 0, dy: -(minDim * 0.40))
        activeCoin = nil
        coinInPlay = false
        isDragging = false
        pullLine?.removeFromParent()
        pullLine = nil
        trajectoryDots.forEach { $0.removeFromParent() }
        trajectoryDots.removeAll()

        // Generate textures sized to this layout
        let coinR = max(size.width * 0.013, 9)
        let pinR  = max(size.width * 0.0065, 4)
        coinTexture = makeCoinTexture(radius: coinR)
        pinTexture  = makePinTexture(radius: pinR)

        buildBoard()
        spawnCoin()
    }

    // MARK: Board

    private func buildBoard() {
        let w = size.width, h = size.height

        // Cabinet frame + blue playfield (visual marker for current build)
        backgroundColor = UIColor(red: 0.08, green: 0.12, blue: 0.28, alpha: 1)

        let woodBG = SKSpriteNode(imageNamed: "wood_background")
        if woodBG.texture != nil {
            woodBG.size = size
            woodBG.position = CGPoint(x: w / 2, y: h / 2)
            woodBG.zPosition = -20
            addChild(woodBG)
        }

        // Playfield (blue)
        let playfieldRect = CGRect(x: w * 0.04, y: h * 0.04,
                                   width: w * 0.92, height: h * 0.92)
        let playfield = SKSpriteNode(color: UIColor(red: 0.28, green: 0.58, blue: 0.95, alpha: 1),
                                     size: playfieldRect.size)
        playfield.position = CGPoint(x: playfieldRect.midX, y: playfieldRect.midY)
        playfield.zPosition = -15
        addChild(playfield)

        playLeft  = playfieldRect.minX + 6
        playRight = playfieldRect.maxX - 6

        // ── Outer cabinet walls (physics)
        addCabinetWalls(rect: playfieldRect)

        // Build inner elements bottom → top so coin/slot z-order looks right
        buildVFunnel(rect: playfieldRect)
        buildPinField(rect: playfieldRect)
        buildSlots(rect: playfieldRect)
        buildLaunchSeat(rect: playfieldRect)
        buildTitle(rect: playfieldRect)
    }

    private func addCabinetWalls(rect: CGRect) {
        // Box edge body around the playfield (left/right/top). Bottom is replaced by funnel + loss sensor.
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))

        let frame = SKShapeNode(path: path)
        frame.strokeColor = UIColor(red: 0.30, green: 0.18, blue: 0.08, alpha: 1)
        frame.lineWidth = 6
        frame.zPosition = 8
        addChild(frame)

        let node = SKNode()
        let body = SKPhysicsBody(edgeChainFrom: path)
        body.restitution = 0.20
        body.friction = 0.10
        body.categoryBitMask = Cat.wall
        body.collisionBitMask = Cat.coin
        node.physicsBody = body
        addChild(node)
    }

    // MARK: Slots

    private func buildSlots(rect: CGRect) {
        // Slots sit near the top of the playfield. Each is a cup open at the top with two dividers.
        let n = slotValues.count

        // 15 % corridor on the right keeps the coin well clear of slot walls on launch.
        let corridorW = rect.width * 0.15
        let bankLeft  = rect.minX + 6
        let bankRight = rect.maxX - corridorW - 6
        let bankW = bankRight - bankLeft
        let stride = bankW / CGFloat(n)

        let cupTop    = rect.minY + rect.height * 0.78
        let cupBottom = rect.minY + rect.height * 0.60
        let cupH = cupTop - cupBottom
        let cupOuterW = stride * 0.88
        let cupInnerW = stride * 0.62      // wider than coin → catchable

        let dividerColor = UIColor(red: 0.30, green: 0.20, blue: 0.08, alpha: 1)
        let labelGold    = UIColor(red: 0.20, green: 0.08, blue: 0.04, alpha: 1)
        let bonusRed     = UIColor(red: 0.80, green: 0.10, blue: 0.10, alpha: 1)

        for i in 0..<n {
            let cx = bankLeft + stride * (CGFloat(i) + 0.5)

            // Cup walls (U shape, opening upward)
            let leftWallX  = cx - cupInnerW / 2
            let rightWallX = cx + cupInnerW / 2
            let outerLX    = cx - cupOuterW / 2
            let outerRX    = cx + cupOuterW / 2

            let cupPath = CGMutablePath()
            cupPath.move(to: CGPoint(x: outerLX, y: cupTop))
            cupPath.addLine(to: CGPoint(x: leftWallX, y: cupTop))
            cupPath.addLine(to: CGPoint(x: leftWallX, y: cupBottom))
            cupPath.addLine(to: CGPoint(x: rightWallX, y: cupBottom))
            cupPath.addLine(to: CGPoint(x: rightWallX, y: cupTop))
            cupPath.addLine(to: CGPoint(x: outerRX, y: cupTop))

            let vis = SKShapeNode(path: cupPath)
            vis.strokeColor = dividerColor
            vis.lineWidth = 3
            vis.zPosition = 5
            addChild(vis)

            // Slot interior background tint (for visual cup floor)
            let floor = SKSpriteNode(
                color: slotValues[i] == 20
                    ? UIColor(red: 0.95, green: 0.78, blue: 0.20, alpha: 1)
                    : slotValues[i] == 10
                        ? UIColor(red: 0.92, green: 0.55, blue: 0.10, alpha: 1)
                        : UIColor(red: 0.78, green: 0.62, blue: 0.12, alpha: 1),
                size: CGSize(width: cupInnerW - 4, height: cupH - 6))
            floor.position = CGPoint(x: cx, y: (cupTop + cupBottom) / 2)
            floor.zPosition = -2
            addChild(floor)

            // Cup body (edge physics)
            let cupBody = SKPhysicsBody(edgeChainFrom: cupPath)
            cupBody.restitution = 0.05
            cupBody.friction = 0.5
            cupBody.categoryBitMask = Cat.wall
            cupBody.collisionBitMask = Cat.coin
            let cupNode = SKNode()
            cupNode.physicsBody = cupBody
            addChild(cupNode)

            // Win sensor sits at the bottom of the cup (below the dividers)
            let sensor = SKSpriteNode(color: .clear,
                                      size: CGSize(width: cupInnerW * 0.78, height: 8))
            sensor.position = CGPoint(x: cx, y: cupBottom + 6)
            sensor.name = "slot_\(i)"
            sensor.zPosition = 6
            let sb = SKPhysicsBody(rectangleOf: sensor.size)
            sb.isDynamic = false
            sb.categoryBitMask = Cat.slot
            sb.collisionBitMask = 0
            sb.contactTestBitMask = Cat.coin
            sensor.physicsBody = sb
            addChild(sensor)

            // Label inside the cup
            let lbl = SKLabelNode(text: slotLabels[i])
            lbl.fontName  = "Helvetica-Bold"
            lbl.fontSize  = min(stride * 0.30, 14)
            lbl.fontColor = slotValues[i] == 20 ? bonusRed : labelGold
            lbl.position = CGPoint(x: cx, y: (cupTop + cupBottom) / 2)
            lbl.verticalAlignmentMode = .center
            lbl.zPosition = 4
            addChild(lbl)
        }

        // Decorative top rail above the cups (top mouth of the playfield, where the coin sails across)
        let rail = SKSpriteNode(color: UIColor(red: 0.30, green: 0.20, blue: 0.08, alpha: 1),
                                size: CGSize(width: bankW + 8, height: 2))
        rail.position = CGPoint(x: (bankLeft + bankRight) / 2, y: cupTop + 1)
        rail.zPosition = 4
        addChild(rail)
    }

    // MARK: Pin Field

    private func buildPinField(rect: CGRect) {
        // Match the 15 % corridor used by slots.
        let corridorW = rect.width * 0.15
        let gridLeft  = rect.minX + 12
        let gridRight = rect.maxX - corridorW - 12
        let gridTop    = rect.minY + rect.height * 0.55
        let gridBottom = rect.minY + rect.height * 0.20

        let cols = 9
        let rows = 9
        let colSpacing = (gridRight - gridLeft) / CGFloat(cols + 1)
        let rowSpacing = (gridTop - gridBottom) / CGFloat(rows + 1)

        for row in 1...rows {
            let y = gridBottom + CGFloat(row) * rowSpacing
            let stagger: CGFloat = (row % 2 == 0) ? colSpacing * 0.5 : 0
            for col in 1...cols {
                let x = gridLeft + CGFloat(col) * colSpacing + stagger
                if x > gridRight - colSpacing * 0.25 { continue }
                placePin(at: CGPoint(x: x, y: y))
            }
        }
    }

    private func placePin(at point: CGPoint) {
        let pinR: CGFloat = max(size.width * 0.0065, 4)
        let pin = SKSpriteNode()
        if let tex = pinTexture {
            pin.texture = tex
            pin.size = CGSize(width: pinR * 2.4, height: pinR * 2.4)
        } else {
            pin.size = CGSize(width: pinR * 2, height: pinR * 2)
            pin.color = UIColor(red: 0.78, green: 0.62, blue: 0.22, alpha: 1)
        }
        pin.position = point
        pin.zPosition = 3

        let body = SKPhysicsBody(circleOfRadius: pinR * 0.9)
        body.isDynamic = false
        body.restitution = 0.65
        body.friction = 0.08
        body.categoryBitMask = Cat.pin
        body.collisionBitMask = Cat.coin
        body.contactTestBitMask = Cat.coin
        pin.physicsBody = body
        addChild(pin)
    }

    // MARK: V Funnel (loss area)

    private func buildVFunnel(rect: CGRect) {
        let centerX = rect.midX
        let bottomY = rect.minY + rect.height * 0.04
        let topY    = rect.minY + rect.height * 0.17

        let walls = [
            (CGPoint(x: rect.minX + 4, y: topY), CGPoint(x: centerX - 18, y: bottomY)),
            (CGPoint(x: rect.maxX - 4, y: topY), CGPoint(x: centerX + 18, y: bottomY))
        ]

        for (a, b) in walls {
            let p = CGMutablePath()
            p.move(to: a)
            p.addLine(to: b)

            let vis = SKShapeNode(path: p)
            vis.strokeColor = UIColor(red: 0.30, green: 0.20, blue: 0.08, alpha: 1)
            vis.lineWidth = 4
            vis.zPosition = 5
            addChild(vis)

            let edge = SKNode()
            let eb = SKPhysicsBody(edgeFrom: a, to: b)
            eb.restitution = 0.10
            eb.friction = 0.20
            eb.categoryBitMask = Cat.wall
            eb.collisionBitMask = Cat.coin
            edge.physicsBody = eb
            addChild(edge)
        }

        // Invisible loss sensor at the funnel mouth
        let loss = SKSpriteNode(color: .clear,
                                size: CGSize(width: 60, height: 14))
        loss.position = CGPoint(x: centerX, y: bottomY + 8)
        loss.name = "lossZone"
        loss.zPosition = 1
        let lb = SKPhysicsBody(rectangleOf: loss.size)
        lb.isDynamic = false
        lb.categoryBitMask = Cat.loss
        lb.collisionBitMask = 0
        lb.contactTestBitMask = Cat.coin
        loss.physicsBody = lb
        addChild(loss)
    }

    // MARK: Launch Seat (bottom-right where the coin rests)

    private func buildLaunchSeat(rect: CGRect) {
        let corridorW = rect.width * 0.15
        let ledgeColor = UIColor(red: 0.30, green: 0.20, blue: 0.08, alpha: 1)
        coinRadius = max(size.width * 0.014, 10)

        // Platform sits at the BOTTOM of the slot row in the clear right corridor.
        // The coin arcs UP and LEFT (above the slot tops), then falls into a cup.
        let anchorX = rect.maxX - corridorW * 0.50
        let anchorY = rect.minY + rect.height * 0.57   // just below slot bottoms (0.60)
        launchAnchor = CGPoint(x: anchorX, y: anchorY)

        // Pull distance: comfortable thumb stretch.
        maxPullDistance = min(rect.width, rect.height) * 0.20

        // Speed scale: at full 45° pull the coin should just reach the far left wall.
        // Range at 45° = v²/g. Target range = 1.2 × bank width.
        let bankW = (rect.maxX - corridorW - 6) - (rect.minX + 6)
        let g     = Double(min(rect.width, rect.height) * 0.92 * 0.40)
        let v45   = sqrt(bankW * 1.45 * g)
        launchSpeedScale = CGFloat(v45) / maxPullDistance
        maxLaunchSpeed   = CGFloat(v45) * 1.8

        // Horizontal shelf only — no vertical bars above the coin (they blocked the arc).
        let shelfW = corridorW * 0.75
        let shelf = SKSpriteNode(color: ledgeColor,
                                 size: CGSize(width: shelfW, height: 4))
        shelf.position  = CGPoint(x: anchorX, y: anchorY - coinRadius - 2)
        shelf.zPosition = 5
        addChild(shelf)

        let hint = SKLabelNode(text: "DRA ↘ SLIPP")
        hint.fontName  = "Helvetica-Bold"
        hint.fontSize  = 9
        hint.fontColor = UIColor(red: 0.25, green: 0.15, blue: 0.05, alpha: 0.85)
        hint.position  = CGPoint(x: anchorX, y: anchorY - coinRadius - 14)
        hint.zPosition = 4
        addChild(hint)
    }

    // MARK: Title

    private func buildTitle(rect: CGRect) {
        let title = SKLabelNode(text: "GEILO  1982")
        title.fontName = "Helvetica-Bold"
        title.fontSize = 12
        title.fontColor = UIColor(red: 0.30, green: 0.15, blue: 0.05, alpha: 0.85)
        title.position = CGPoint(x: rect.midX, y: rect.maxY - 12)
        title.zPosition = 9
        addChild(title)
    }

    // MARK: - Coin

    func spawnCoin() {
        activeCoin?.removeFromParent()
        activeCoin = nil
        coinInPlay = false

        let coinR = coinRadius > 0 ? coinRadius : max(size.width * 0.014, 10)
        let coin = SKSpriteNode()
        if let tex = coinTexture {
            coin.texture = tex
            coin.size = CGSize(width: coinR * 2, height: coinR * 2)
        } else {
            coin.size = CGSize(width: coinR * 2, height: coinR * 2)
            coin.color = .systemYellow
        }
        coin.position = coinRestPosition()
        coin.zPosition = 10
        coin.name = "coin"

        let body = SKPhysicsBody(circleOfRadius: coinR * 0.92)
        body.isDynamic = false           // static on seat — avoids physics eating launch velocity
        body.affectedByGravity = false
        body.velocity = .zero
        body.mass = 0.08
        body.restitution = 0.45
        body.linearDamping = 0.02
        body.angularDamping = 0.20
        body.friction = 0.15
        body.categoryBitMask = Cat.coin
        body.collisionBitMask = 0        // no collisions while sitting idle
        body.contactTestBitMask = Cat.slot | Cat.pin | Cat.loss
        body.usesPreciseCollisionDetection = true
        coin.physicsBody = body

        addChild(coin)
        activeCoin = coin
    }

    // MARK: - Touch (slingshot: coin fixed on platform, finger sets power & angle)

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !coinInPlay, !isDragging,
              let coin = activeCoin,
              let t = touches.first else { return }

        let p = t.location(in: self)
        let hitRadius = max(coin.size.width, coin.size.height) * 1.4
        guard hypot(p.x - launchAnchor.x, p.y - launchAnchor.y) <= hitRadius else { return }

        isDragging = true
        pullFingerPoint = launchAnchor
        coin.removeAllActions()
        resetCoinOnSeat(coin)
        refreshAimVisuals()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isDragging, let t = touches.first else { return }
        pullFingerPoint = clampedFingerPoint(t.location(in: self))
        refreshAimVisuals()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        defer { endDrag() }
        guard isDragging, let coin = activeCoin else { return }

        // Do NOT read release touch — finger lifts on the coin and would zero the pull.
        let pull    = pullVectorFromFinger()
        let pullLen = hypot(pull.dx, pull.dy)

        guard pullLen >= 12, hypot(aimedLaunchVelocity.dx, aimedLaunchVelocity.dy) > 20 else {
            resetCoinOnSeat(coin)
            return
        }

        fireCoin(coin, velocity: aimedLaunchVelocity)

        run(sndFlick)
        impact.impactOccurred()
        impact.prepare()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        endDrag()
        if let coin = activeCoin { resetCoinOnSeat(coin) }
    }

    private func coinRestPosition() -> CGPoint {
        launchAnchor
    }

    private func resetCoinOnSeat(_ coin: SKSpriteNode) {
        coin.removeAllActions()
        coin.position = coinRestPosition()
        guard let body = coin.physicsBody else { return }
        body.isDynamic = false
        body.velocity = .zero
        body.angularVelocity = 0
        body.affectedByGravity = false
        body.collisionBitMask = 0
    }

    /// Where the finger is pulling (down-right of the seat); coin does not move.
    private func clampedFingerPoint(_ finger: CGPoint) -> CGPoint {
        var dx = finger.x - launchAnchor.x
        var dy = finger.y - launchAnchor.y
        if dx < 0 { dx = 0 }
        if dy > 0 { dy = 0 }
        let len = hypot(dx, dy)
        guard len > 0 else { return launchAnchor }
        let s = min(len, maxPullDistance) / len
        return CGPoint(x: launchAnchor.x + dx * s, y: launchAnchor.y + dy * s)
    }

    /// Launch impulse direction: from finger back toward the coin (opposite of drag).
    private func pullVectorFromFinger() -> CGVector {
        CGVector(dx: launchAnchor.x - pullFingerPoint.x,
                 dy: launchAnchor.y - pullFingerPoint.y)
    }

    /// Angry Birds: speed from pull length (|pull|), direction up-left over the slots.
    /// Uses Pythagoras — vy² + vx² = speed² with vy always positive (upward).
    private func launchVelocity(pullLen: CGFloat, pull: CGVector) -> CGVector {
        guard pullLen >= 12 else { return .zero }
        let speed = min(pullLen * launchSpeedScale, maxLaunchSpeed)
        let power = min(pullLen / maxPullDistance, 1.0)

        // Steeper pull (more downward) → higher arc; shallow pull → flatter shot.
        let pullTilt = pullLen > 0 ? min(max(pull.dy / pullLen, 0), 1) : 0.5
        let vy = speed * (0.42 + 0.38 * max(pullTilt, power * 0.5))
        let vx = sqrt(max(speed * speed - vy * vy, speed * speed * 0.08))
        return CGVector(dx: -vx, dy: vy)   // always left + up
    }

    private func refreshAimVisuals() {
        let pull    = pullVectorFromFinger()
        let pullLen = hypot(pull.dx, pull.dy)
        aimedLaunchVelocity = launchVelocity(pullLen: pullLen, pull: pull)
        updateSlingshotVisual(stretchPoint: pullFingerPoint, velocity: aimedLaunchVelocity)
    }

    /// Elastic to finger; parabolic dot trail from the coin on the platform.
    private func updateSlingshotVisual(stretchPoint: CGPoint, velocity: CGVector) {
        let elasticPath = CGMutablePath()
        elasticPath.move(to: launchAnchor)
        elasticPath.addLine(to: stretchPoint)
        if pullLine == nil {
            let line = SKShapeNode()
            line.strokeColor = UIColor(red: 0.45, green: 0.28, blue: 0.08, alpha: 0.90)
            line.lineWidth   = 2.5
            line.zPosition   = 12
            addChild(line)
            pullLine = line
        }
        pullLine?.path = elasticPath

        trajectoryDots.forEach { $0.removeFromParent() }
        trajectoryDots.removeAll()

        let pullLen = hypot(launchAnchor.x - stretchPoint.x, launchAnchor.y - stretchPoint.y)
        guard pullLen > 4, hypot(velocity.dx, velocity.dy) > 20 else { return }

        let g: CGFloat = physicsWorld.gravity.dy
        let dt: CGFloat = 0.055
        let steps = 24
        var px = launchAnchor.x
        var py = launchAnchor.y
        var vx = velocity.dx
        var vy = velocity.dy

        for i in 0..<steps {
            px += vx * dt
            vy += g * dt
            py += vy * dt
            guard px > 0, px < size.width, py > 0, py < size.height else { break }

            let t = CGFloat(steps - i) / CGFloat(steps)
            let dot = SKShapeNode(circleOfRadius: max(coinRadius * 0.20 * t, 1.5))
            dot.fillColor   = UIColor(red: 0.95, green: 0.80, blue: 0.20, alpha: 0.35 + 0.45 * t)
            dot.strokeColor = .clear
            dot.position    = CGPoint(x: px, y: py)
            dot.zPosition   = 11
            addChild(dot)
            trajectoryDots.append(dot)
        }
    }

    private func fireCoin(_ coin: SKSpriteNode, velocity: CGVector) {
        coin.removeAllActions()
        coin.position = launchAnchor
        coinInPlay = true
        coinLaunchTime = ProcessInfo.processInfo.systemUptime

        // Fresh dynamic body so SpriteKit never zeroes our launch velocity.
        let r = coinRadius * 0.92
        let launchBody = SKPhysicsBody(circleOfRadius: r)
        launchBody.mass = 0.08
        launchBody.restitution = 0.45
        launchBody.linearDamping = 0.02
        launchBody.angularDamping = 0.20
        launchBody.friction = 0.15
        launchBody.categoryBitMask = Cat.coin
        launchBody.contactTestBitMask = Cat.slot | Cat.pin | Cat.loss
        launchBody.usesPreciseCollisionDetection = true
        launchBody.isDynamic = true
        launchBody.affectedByGravity = true
        launchBody.collisionBitMask = 0
        launchBody.velocity = velocity
        launchBody.angularVelocity = CGFloat.random(in: -3...3)
        coin.physicsBody = launchBody

        coin.run(.sequence([
            .wait(forDuration: 0.30),
            .run { [weak coin] in coin?.physicsBody?.collisionBitMask = Cat.pin | Cat.wall }
        ]))
    }

    private func endDrag() {
        isDragging = false
        pullLine?.removeFromParent()
        pullLine = nil
        trajectoryDots.forEach { $0.removeFromParent() }
        trajectoryDots.removeAll()
    }

    // MARK: - Update

    override func update(_ currentTime: TimeInterval) {
        guard let coin = activeCoin else { return }

        // Safety: respawn if coin escapes or stalls
        let w = size.width, h = size.height
        if coin.position.y < -80 || coin.position.y > h + 80 ||
           coin.position.x < -80 || coin.position.x > w + 80 {
            handleLoss(coin)
            return
        }
        if coinInPlay, currentTime - coinLaunchTime > 14 {
            handleLoss(coin)
        }
    }

    // MARK: - Physics Contact

    func didBegin(_ contact: SKPhysicsContact) {
        let a = contact.bodyA, b = contact.bodyB

        // Pin clink
        if (a.categoryBitMask == Cat.pin && b.categoryBitMask == Cat.coin) ||
           (b.categoryBitMask == Cat.pin && a.categoryBitMask == Cat.coin) {
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastClinkTime > 0.05 { lastClinkTime = now; run(sndClink) }
        }

        // Slot win
        if let (slotNode, coinNode) = resolve(a, b, cat: Cat.slot),
           coinNode == activeCoin,
           let vel = coinNode.physicsBody?.velocity,
           vel.dy < 50 // must be falling into the cup, not just brushing past
        {
            guard let idx = slotNode.name?.split(separator: "_").last
                .flatMap({ Int($0) }),
                  idx >= 0, idx < slotValues.count else { return }

            let value = slotValues[idx]
            coinNode.removeFromParent()
            activeCoin = nil
            coinInPlay = false

            run(sndPayout)
            scoreModel?.addPayout(value)
            flash(at: slotNode.position, color: value == 20 ? .systemRed : .yellow)
            respawn(after: 0.65)
        }

        // Loss zone
        if let (_, coinNode) = resolve(a, b, cat: Cat.loss),
           coinNode == activeCoin {
            handleLoss(coinNode)
        }
    }

    private func resolve(_ a: SKPhysicsBody, _ b: SKPhysicsBody,
                         cat: UInt32) -> (SKNode, SKSpriteNode)? {
        if a.categoryBitMask == cat, b.categoryBitMask == Cat.coin,
           let sn = a.node, let cn = b.node as? SKSpriteNode { return (sn, cn) }
        if b.categoryBitMask == cat, a.categoryBitMask == Cat.coin,
           let sn = b.node, let cn = a.node as? SKSpriteNode { return (sn, cn) }
        return nil
    }

    private func handleLoss(_ coin: SKSpriteNode) {
        coin.removeFromParent()
        if activeCoin === coin { activeCoin = nil }
        coinInPlay = false
        scoreModel?.coinLost()
        respawn(after: 0.55)
    }

    private func respawn(after delay: TimeInterval) {
        run(.sequence([
            .wait(forDuration: delay),
            .run { [weak self] in self?.spawnCoin() }
        ]))
    }

    private func flash(at pos: CGPoint, color: UIColor) {
        let f = SKSpriteNode(color: color, size: CGSize(width: 56, height: 36))
        f.position  = pos
        f.zPosition = 15
        f.alpha = 0.78
        addChild(f)
        f.run(.sequence([.fadeOut(withDuration: 0.40), .removeFromParent()]))
    }

    // MARK: - Textures

    private func makePinTexture(radius r: CGFloat) -> SKTexture? {
        let root = SKNode()
        let outer = SKShapeNode(circleOfRadius: r)
        outer.fillColor = UIColor(red: 0.85, green: 0.72, blue: 0.28, alpha: 1)
        outer.strokeColor = UIColor(red: 0.40, green: 0.28, blue: 0.06, alpha: 1)
        outer.lineWidth = max(r * 0.20, 0.8)
        root.addChild(outer)

        let highlight = SKShapeNode(circleOfRadius: r * 0.45)
        highlight.fillColor = UIColor(white: 1, alpha: 0.55)
        highlight.strokeColor = .clear
        highlight.position = CGPoint(x: -r * 0.25, y: r * 0.25)
        root.addChild(highlight)

        return view?.texture(from: root, crop: CGRect(
            x: -r * 1.3, y: -r * 1.3, width: r * 2.6, height: r * 2.6))
    }

    private func makeCoinTexture(radius r: CGFloat) -> SKTexture? {
        let root = SKNode()
        let face = SKShapeNode(circleOfRadius: r)
        face.fillColor = UIColor(red: 0.78, green: 0.72, blue: 0.40, alpha: 1)
        face.strokeColor = UIColor(red: 0.40, green: 0.30, blue: 0.10, alpha: 1)
        face.lineWidth = max(r * 0.10, 1)
        root.addChild(face)

        // Classic Norwegian 1 kr center hole
        let hole = SKShapeNode(circleOfRadius: r * 0.18)
        hole.fillColor = UIColor(red: 0.20, green: 0.12, blue: 0.04, alpha: 1)
        hole.strokeColor = UIColor(red: 0.10, green: 0.06, blue: 0.02, alpha: 1)
        hole.lineWidth = 0.6
        root.addChild(hole)

        let label = SKLabelNode(text: "1 KR")
        label.fontName = "Helvetica-Bold"
        label.fontSize = max(r * 0.65, 6)
        label.fontColor = UIColor(red: 0.35, green: 0.25, blue: 0.05, alpha: 1)
        label.verticalAlignmentMode = .center
        label.position = CGPoint(x: 0, y: -r * 0.55)
        root.addChild(label)

        return view?.texture(from: root, crop: CGRect(
            x: -r * 1.2, y: -r * 1.2, width: r * 2.4, height: r * 2.4))
    }
}
