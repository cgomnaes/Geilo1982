//
//  Geilo1982Scene.swift
//  Geilo1982
//
//  Faithful recreation of the Røde Kors T8 "knipsekasse" coin-flick machine.
//  Coin is launched from the bottom-right, arcs up and left across the payout
//  slots at the top, then falls through a dense pin grid. Slots at the top
//  catch winners; missed coins funnel to the bottom loss zone.
//

import Combine
import SpriteKit
import UIKit

// MARK: - Physics Categories

private enum Cat {
    static let coin: UInt32    = 0x1 << 0
    static let pin: UInt32     = 0x1 << 1
    static let slot: UInt32    = 0x1 << 2
    static let wall: UInt32    = 0x1 << 3
    static let loss: UInt32    = 0x1 << 4
}

// MARK: - Score Model

final class GameScoreModel: ObservableObject {
    @Published var score: Int = 0
    @Published var lastResult: String = ""

    func addPayout(_ kr: Int) {
        score += kr
        lastResult = "+\(kr) kr"
    }

    func coinLost() {
        lastResult = "Tapt"
    }
}

// MARK: - Scene

final class Geilo1982Scene: SKScene, SKPhysicsContactDelegate {

    weak var scoreModel: GameScoreModel?

    // Slot configuration matching the T8 (left → right)
    private let slotValues  = [20, 5, 3, 2, 10, 2, 3, 5, 20]
    private let slotLabels  = ["BONUS", "5:00", "3:00", "2:00", "10:00", "2:00", "3:00", "5:00", "BONUS"]

    // State
    private var activeCoin: SKSpriteNode?
    private var knipsStart: TimeInterval?
    private var coinInPlay = false
    private var coinLaunchTime: TimeInterval = 0
    private var lastClinkTime: TimeInterval = 0
    private var pendingDX: CGFloat = 0

    // Haptics
    private let impactFeedback = UIImpactFeedbackGenerator(style: .heavy)

    // Sounds (fail gracefully if files missing)
    private lazy var payoutSound = SKAction.playSoundFileNamed("payout.mp3", waitForCompletion: false)
    private lazy var clinkSound  = SKAction.playSoundFileNamed("clink.mp3", waitForCompletion: false)
    private lazy var flickSound  = SKAction.playSoundFileNamed("flick.mp3", waitForCompletion: false)

    // MARK: Init

    override init(size: CGSize) {
        super.init(size: size)
        scaleMode = .resizeFill
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Scene Lifecycle

    override func didMove(to view: SKView) {
        super.didMove(to: view)
        backgroundColor = UIColor(red: 0.18, green: 0.12, blue: 0.06, alpha: 1)
        physicsWorld.gravity = CGVector(dx: 0, dy: -4.0)
        physicsWorld.contactDelegate = self
        impactFeedback.prepare()

        let sz = view.bounds.size
        if sz.width > 10, sz.height > 10 { rebuild(for: sz) }
    }

    func rebuild(for newSize: CGSize) {
        removeAllChildren()
        size = newSize
        physicsWorld.contactDelegate = self
        physicsWorld.gravity = CGVector(dx: 0, dy: -4.0)
        activeCoin = nil
        coinInPlay = false
        pendingDX = 0
        layoutBoard()
        spawnCoin()
    }

    // MARK: - Layout

    private func layoutBoard() {
        let w = size.width
        let h = size.height

        addBackgrounds(w: w, h: h)
        addWalls(w: w, h: h)
        addSlotArea(w: w, h: h)
        addPinGrid(w: w, h: h)
        addVFunnel(w: w, h: h)
        addLossZone(w: w, h: h)
        addLaunchChannel(w: w, h: h)
        addTitle(w: w, h: h)
    }

    // MARK: Backgrounds

    private func addBackgrounds(w: CGFloat, h: CGFloat) {
        // Try user-supplied wood texture for the full frame
        if let bg = Self.makeSpriteIfAssetExists(named: "wood_background") {
            bg.position = CGPoint(x: w / 2, y: h / 2)
            bg.size = size
            bg.zPosition = -10
            addChild(bg)
        }

        // Amber area behind slots
        let amber = SKSpriteNode(
            color: UIColor(red: 0.82, green: 0.55, blue: 0.10, alpha: 1),
            size: CGSize(width: w * 0.82, height: h * 0.22))
        amber.position = CGPoint(x: w * 0.44, y: h * 0.88)
        amber.zPosition = -5
        addChild(amber)

        // Dark backing behind pin grid
        let dark = SKSpriteNode(
            color: UIColor(red: 0.05, green: 0.05, blue: 0.05, alpha: 1),
            size: CGSize(width: w * 0.82, height: h * 0.62))
        dark.position = CGPoint(x: w * 0.44, y: h * 0.46)
        dark.zPosition = -5
        addChild(dark)
    }

    // MARK: Walls

    private func addWalls(w: CGFloat, h: CGFloat) {
        let wallColor = UIColor(red: 0.25, green: 0.17, blue: 0.10, alpha: 1)
        let thick: CGFloat = 6

        let specs: [(CGPoint, CGSize)] = [
            (CGPoint(x: w * 0.03, y: h * 0.50), CGSize(width: thick, height: h)),
            (CGPoint(x: w * 0.85, y: h * 0.50), CGSize(width: thick, height: h)),
            (CGPoint(x: w * 0.44, y: h * 0.98), CGSize(width: w * 0.82, height: thick)),
        ]

        for (pos, sz) in specs {
            let node = SKSpriteNode(color: wallColor, size: sz)
            node.position = pos
            node.zPosition = 3
            let body = SKPhysicsBody(rectangleOf: sz)
            body.isDynamic = false
            body.restitution = 0.25
            body.friction = 0.2
            body.categoryBitMask = Cat.wall
            body.collisionBitMask = Cat.coin
            node.physicsBody = body
            addChild(node)
        }
    }

    // MARK: Slot Area (across the top)

    private func addSlotArea(w: CGFloat, h: CGFloat) {
        let playLeft  = w * 0.03 + 3
        let playRight = w * 0.85 - 3
        let playW = playRight - playLeft

        let count = slotValues.count
        let divCount = count + 1
        let divW: CGFloat = max(5, w * 0.006)
        let slotW = (playW - CGFloat(divCount) * divW) / CGFloat(count)
        let stride = slotW + divW

        let divTop    = h * 0.92
        let divBottom = h * 0.77
        let divH = divTop - divBottom
        let divCY = (divTop + divBottom) / 2

        let sensorH: CGFloat = h * 0.05
        let sensorCY = divTop - sensorH / 2

        let dividerColor = UIColor(red: 0.30, green: 0.26, blue: 0.22, alpha: 1)

        // Dividers (physical walls between slots)
        for i in 0...count {
            let x = playLeft + CGFloat(i) * stride + divW / 2
            let node = SKSpriteNode(color: dividerColor, size: CGSize(width: divW, height: divH))
            node.position = CGPoint(x: x, y: divCY)
            node.zPosition = 4
            let body = SKPhysicsBody(rectangleOf: node.size)
            body.isDynamic = false
            body.restitution = 0.35
            body.friction = 0.05
            body.categoryBitMask = Cat.wall
            body.collisionBitMask = Cat.coin
            node.physicsBody = body
            addChild(node)
        }

        // Sensors + labels
        for i in 0..<count {
            let x = playLeft + CGFloat(i) * stride + divW + slotW / 2

            // Invisible sensor
            let sensor = SKSpriteNode(color: .clear,
                                      size: CGSize(width: slotW * 0.80, height: sensorH))
            sensor.position = CGPoint(x: x, y: sensorCY)
            sensor.name = "slot_\(i)"
            sensor.zPosition = 5
            let sb = SKPhysicsBody(rectangleOf: sensor.size)
            sb.isDynamic = false
            sb.categoryBitMask = Cat.slot
            sb.collisionBitMask = 0
            sb.contactTestBitMask = Cat.coin
            sensor.physicsBody = sb
            addChild(sensor)

            // Colored backdrop per slot
            let tint: UIColor = slotValues[i] == 20
                ? .systemRed.withAlphaComponent(0.25)
                : slotValues[i] == 10
                    ? UIColor.systemYellow.withAlphaComponent(0.22)
                    : UIColor(white: 1, alpha: 0.06)
            let bg = SKSpriteNode(color: tint,
                                  size: CGSize(width: slotW * 0.88, height: divH * 0.90))
            bg.position = CGPoint(x: x, y: divCY)
            bg.zPosition = -3
            addChild(bg)

            // Value label
            let label = SKLabelNode(text: slotLabels[i])
            label.fontName = "Helvetica-Bold"
            label.fontSize = min(slotW * 0.32, 16)
            label.fontColor = slotValues[i] == 20 ? .systemRed
                : slotValues[i] == 10 ? .yellow : .white
            label.position = CGPoint(x: x, y: divTop + 4)
            label.verticalAlignmentMode = .bottom
            label.horizontalAlignmentMode = .center
            label.zPosition = 6
            addChild(label)
        }
    }

    // MARK: Pin Grid (staggered, left 72 % of play width)

    private func addPinGrid(w: CGFloat, h: CGFloat) {
        let gridLeft   = w * 0.05
        let gridRight  = w * 0.74
        let gridTop    = h * 0.73
        let gridBottom = h * 0.16
        let gridW = gridRight - gridLeft
        let gridH = gridTop - gridBottom

        let cols = 14
        let rows = 10
        let colSpacing = gridW / CGFloat(cols + 1)
        let rowSpacing = gridH / CGFloat(rows + 1)

        for row in 1...rows {
            let y = gridBottom + CGFloat(row) * rowSpacing
            let stagger: CGFloat = (row % 2 == 0) ? colSpacing * 0.5 : 0
            for col in 1...cols {
                let x = gridLeft + CGFloat(col) * colSpacing + stagger
                if x > gridRight - colSpacing * 0.25 { continue }
                if x < gridLeft  + colSpacing * 0.25 { continue }
                addPin(at: CGPoint(x: x, y: y))
            }
        }
    }

    private func addPin(at point: CGPoint) {
        let pinR: CGFloat = max(size.width * 0.006, 4)
        let pin = Self.makeSpriteIfAssetExists(named: "brass_pin") ?? SKSpriteNode()
        if pin.texture == nil {
            pin.size = CGSize(width: pinR * 2, height: pinR * 2)
            let circle = SKShapeNode(circleOfRadius: pinR)
            circle.fillColor = UIColor(red: 0.78, green: 0.67, blue: 0.35, alpha: 1)
            circle.strokeColor = UIColor(red: 0.62, green: 0.52, blue: 0.26, alpha: 1)
            circle.lineWidth = 0.8
            if let tex = view?.texture(from: circle) {
                pin.texture = tex
            } else {
                pin.color = UIColor(red: 0.78, green: 0.67, blue: 0.35, alpha: 1)
            }
        }
        pin.position = point
        pin.zPosition = 2

        let body = SKPhysicsBody(circleOfRadius: pinR * 0.9)
        body.isDynamic = false
        body.restitution = 0.80
        body.friction = 0.08
        body.categoryBitMask = Cat.pin
        body.collisionBitMask = Cat.coin
        body.contactTestBitMask = Cat.coin
        pin.physicsBody = body
        addChild(pin)
    }

    // MARK: V-Shaped Funnel

    private func addVFunnel(w: CGFloat, h: CGFloat) {
        let funnelColor = UIColor(red: 0.22, green: 0.18, blue: 0.12, alpha: 1)
        let centerX = w * 0.44
        let bottomY = h * 0.04

        let leftStart  = CGPoint(x: w * 0.04, y: h * 0.16)
        let leftEnd    = CGPoint(x: centerX - 15, y: bottomY)
        let rightStart = CGPoint(x: w * 0.74, y: h * 0.16)
        let rightEnd   = CGPoint(x: centerX + 15, y: bottomY)

        for (a, b) in [(leftStart, leftEnd), (rightStart, rightEnd)] {
            let path = CGMutablePath()
            path.move(to: a)
            path.addLine(to: b)
            let visual = SKShapeNode(path: path)
            visual.strokeColor = funnelColor
            visual.lineWidth = 4
            visual.zPosition = 3
            addChild(visual)

            let edge = SKNode()
            edge.physicsBody = SKPhysicsBody(edgeFrom: a, to: b)
            edge.physicsBody?.friction = 0.1
            edge.physicsBody?.restitution = 0.15
            edge.physicsBody?.categoryBitMask = Cat.wall
            edge.physicsBody?.collisionBitMask = Cat.coin
            addChild(edge)
        }
    }

    // MARK: Loss Zone (bottom center)

    private func addLossZone(w: CGFloat, h: CGFloat) {
        let zone = SKSpriteNode(color: .clear,
                                size: CGSize(width: w * 0.12, height: h * 0.05))
        zone.position = CGPoint(x: w * 0.44, y: h * 0.02)
        zone.name = "lossZone"
        zone.zPosition = 1
        let body = SKPhysicsBody(rectangleOf: zone.size)
        body.isDynamic = false
        body.categoryBitMask = Cat.loss
        body.collisionBitMask = 0
        body.contactTestBitMask = Cat.coin
        zone.physicsBody = body
        addChild(zone)
    }

    // MARK: Launch Channel (right side, visual + guide wall)

    private func addLaunchChannel(w: CGFloat, h: CGFloat) {
        let channelLeft = w * 0.77
        let channelTop  = h * 0.73

        // Thin guide wall on the left side of the channel
        let wallH = channelTop - h * 0.02
        let guide = SKSpriteNode(
            color: UIColor(red: 0.28, green: 0.20, blue: 0.12, alpha: 1),
            size: CGSize(width: 3, height: wallH))
        guide.position = CGPoint(x: channelLeft, y: h * 0.02 + wallH / 2)
        guide.zPosition = 3
        let gb = SKPhysicsBody(rectangleOf: guide.size)
        gb.isDynamic = false
        gb.restitution = 0.05
        gb.friction = 0.01
        gb.categoryBitMask = Cat.wall
        gb.collisionBitMask = Cat.coin
        guide.physicsBody = gb
        addChild(guide)

        // Visual: faint channel background
        let chBG = SKSpriteNode(
            color: UIColor(white: 0.08, alpha: 1),
            size: CGSize(width: w * 0.85 - channelLeft, height: wallH))
        chBG.position = CGPoint(x: (channelLeft + w * 0.85) / 2, y: guide.position.y)
        chBG.zPosition = -6
        addChild(chBG)

        // "KNIPS!" hint label
        let hint = SKLabelNode(text: "KNIPS!")
        hint.fontName = "Helvetica-Bold"
        hint.fontSize = 11
        hint.fontColor = UIColor(white: 0.35, alpha: 1)
        hint.position = CGPoint(x: (channelLeft + w * 0.85) / 2, y: h * 0.20)
        hint.zPosition = 1
        addChild(hint)
    }

    // MARK: Title

    private func addTitle(w: CGFloat, h: CGFloat) {
        let title = SKLabelNode(text: "GEILO 1982")
        title.fontName = "Helvetica-Bold"
        title.fontSize = 13
        title.fontColor = UIColor(red: 0.82, green: 0.72, blue: 0.50, alpha: 1)
        title.position = CGPoint(x: w * 0.44, y: h * 0.965)
        title.verticalAlignmentMode = .bottom
        title.horizontalAlignmentMode = .center
        title.zPosition = 10
        addChild(title)
    }

    // MARK: - Coin

    func spawnCoin() {
        activeCoin?.removeFromParent()
        activeCoin = nil
        coinInPlay = false
        pendingDX = 0

        let w = size.width
        let h = size.height
        let coinR: CGFloat = max(w * 0.013, 9)

        let coin = Self.makeSpriteIfAssetExists(named: "coin_1kr") ?? SKSpriteNode()
        if coin.texture == nil {
            coin.size = CGSize(width: coinR * 2, height: coinR * 2)
            let disc = SKShapeNode(circleOfRadius: coinR)
            disc.fillColor = .systemYellow
            disc.strokeColor = UIColor(red: 0.58, green: 0.52, blue: 0.28, alpha: 1)
            disc.lineWidth = 1.2
            let hole = SKShapeNode(circleOfRadius: coinR * 0.14)
            hole.fillColor = UIColor(red: 0.06, green: 0.06, blue: 0.06, alpha: 1)
            hole.strokeColor = .clear
            disc.addChild(hole)
            if let tex = view?.texture(from: disc) {
                coin.texture = tex
            } else {
                coin.color = .systemYellow
            }
        }

        // Spawn in the launch channel, bottom-right
        coin.position = CGPoint(x: w * 0.83, y: h * 0.08)
        coin.zPosition = 10
        coin.name = "coin"

        let body = SKPhysicsBody(circleOfRadius: coinR * 0.88)
        body.isDynamic = false   // stays still until flicked
        body.mass = 0.15
        body.restitution = 0.50
        body.linearDamping = 0.12
        body.angularDamping = 0.3
        body.friction = 0.15
        body.categoryBitMask = Cat.coin
        body.collisionBitMask = Cat.pin | Cat.wall
        body.contactTestBitMask = Cat.slot | Cat.pin | Cat.loss
        coin.physicsBody = body

        addChild(coin)
        activeCoin = coin
    }

    // MARK: - Touch Handling (the "knips")

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !coinInPlay else { return }
        guard let touch = touches.first else { return }

        let p = touch.location(in: self)
        let now = ProcessInfo.processInfo.systemUptime

        // "Tap on side" emulation: touching the far right edge starts the knips.
        if p.x >= size.width * 0.91 {
            knipsStart = now
            return
        }

        guard activeCoin != nil else { return }
        knipsStart = now
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        defer { knipsStart = nil }
        guard let start = knipsStart,
              let coin = activeCoin,
              let body = coin.physicsBody,
              !coinInPlay else { return }

        coinInPlay = true
        coinLaunchTime = ProcessInfo.processInfo.systemUptime
        body.isDynamic = true

        let raw = ProcessInfo.processInfo.systemUptime - start
        let power = CGFloat(min(max(raw, 0.08), 1.0))

        run(flickSound)

        // Vertical impulse: always strong enough to exit the channel
        let dy: CGFloat = 4.8 + CGFloat.random(in: -0.12...0.12)
        body.applyImpulse(CGVector(dx: 0, dy: dy))

        // Horizontal impulse: stored and applied when the coin exits the channel top
        let maxDX: CGFloat = 2.8
        let dx = -(maxDX * (0.12 + 0.88 * power)) + CGFloat.random(in: -0.18...0.18)
        pendingDX = dx

        body.applyAngularImpulse(CGFloat.random(in: -0.003...0.003))

        impactFeedback.impactOccurred()
        impactFeedback.prepare()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        knipsStart = nil
    }

    // MARK: - Update

    override func update(_ currentTime: TimeInterval) {
        guard let coin = activeCoin else { return }

        // Apply pending horizontal impulse when coin clears the launch channel
        if coinInPlay, pendingDX != 0, coin.position.y > size.height * 0.73 {
            coin.physicsBody?.applyImpulse(CGVector(dx: pendingDX, dy: 0))
            pendingDX = 0
        }

        // Safety: respawn if coin escaped or got stuck for too long
        let w = size.width
        let h = size.height
        if coin.position.y < -60 || coin.position.x < -60 ||
           coin.position.x > w + 60 || coin.position.y > h + 100 {
            handleCoinLoss(coin)
            return
        }
        if coinInPlay, currentTime - coinLaunchTime > 12.0 {
            handleCoinLoss(coin)
        }
    }

    // MARK: - Physics Contact

    func didBegin(_ contact: SKPhysicsContact) {
        let a = contact.bodyA
        let b = contact.bodyB

        // Pin clink
        if (a.categoryBitMask == Cat.pin && b.categoryBitMask == Cat.coin) ||
           (b.categoryBitMask == Cat.pin && a.categoryBitMask == Cat.coin) {
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastClinkTime > 0.06 {
                lastClinkTime = now
                run(clinkSound)
            }
        }

        // Slot win
        if let (slotNode, coinNode) = resolveContact(a, b, category: Cat.slot),
           coinNode == activeCoin {
            let name = slotNode.name ?? ""
            guard let idx = name.split(separator: "_").last.flatMap({ Int($0) }),
                  idx >= 0, idx < slotValues.count else { return }

            let value = slotValues[idx]
            coinNode.removeFromParent()
            activeCoin = nil
            coinInPlay = false

            run(payoutSound)
            scoreModel?.addPayout(value)
            flashEffect(at: slotNode.position, color: value == 20 ? .systemRed : .yellow)
            respawnAfterDelay(0.6)
        }

        // Loss zone
        if let (_, coinNode) = resolveContact(a, b, category: Cat.loss),
           coinNode == activeCoin {
            handleCoinLoss(coinNode)
        }
    }

    // MARK: - Helpers

    private func resolveContact(
        _ a: SKPhysicsBody, _ b: SKPhysicsBody, category: UInt32
    ) -> (sensor: SKNode, coin: SKSpriteNode)? {
        if a.categoryBitMask == category, b.categoryBitMask == Cat.coin,
           let sn = a.node, let cn = b.node as? SKSpriteNode { return (sn, cn) }
        if b.categoryBitMask == category, a.categoryBitMask == Cat.coin,
           let sn = b.node, let cn = a.node as? SKSpriteNode { return (sn, cn) }
        return nil
    }

    private func handleCoinLoss(_ coin: SKSpriteNode) {
        coin.removeFromParent()
        if activeCoin === coin { activeCoin = nil }
        coinInPlay = false
        scoreModel?.coinLost()
        respawnAfterDelay(0.5)
    }

    private func respawnAfterDelay(_ delay: TimeInterval) {
        run(SKAction.sequence([
            SKAction.wait(forDuration: delay),
            SKAction.run { [weak self] in self?.spawnCoin() }
        ]))
    }

    private func flashEffect(at pos: CGPoint, color: UIColor) {
        let flash = SKSpriteNode(color: color, size: CGSize(width: 50, height: 36))
        flash.position = pos
        flash.zPosition = 15
        flash.alpha = 0.75
        addChild(flash)
        flash.run(SKAction.sequence([
            SKAction.fadeOut(withDuration: 0.35),
            SKAction.removeFromParent()
        ]))
    }

    // MARK: - Asset helpers

    private static func makeSpriteIfAssetExists(named name: String) -> SKSpriteNode? {
        guard UIImage(named: name) != nil else { return nil }
        return SKSpriteNode(imageNamed: name)
    }
}
