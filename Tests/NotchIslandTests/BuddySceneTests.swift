import XCTest
import SwiftUI
import AppKit
@testable import NotchIsland

final class BuddySceneTests: XCTestCase {
    func testWeatherPropsMatchWeatherAndTime() {
        XCTAssertEqual(BuddyScene.weather(code: 61, hour: 10), .rain)
        XCTAssertEqual(BuddyScene.weather(code: 95, hour: 10), .rain)
        XCTAssertEqual(BuddyScene.weather(code: 85, hour: 10), .snow)
        XCTAssertEqual(BuddyScene.weather(code: 0, hour: 10), .sunshine)
        XCTAssertEqual(BuddyScene.weather(code: 0, hour: 23), .night)
        XCTAssertEqual(BuddyScene.weather(code: 3, hour: 10), .cloud)
        XCTAssertNil(BuddyScene.weather(code: 999, hour: 10))
    }

    func testDeliveryWinsOverWeatherButExpires() {
        let now = Date(timeIntervalSince1970: 100)
        let delivery = BuddyDelivery(kind: .screenshot, count: 1, date: now)
        let fresh = BuddyCue.select(enabled: true, delivery: delivery, weatherCode: 61, now: now, hour: 10)
        XCTAssertEqual(fresh?.scene, .photo)
        XCTAssertEqual(fresh?.id, delivery.id.uuidString)
        let expired = BuddyCue.select(enabled: true, delivery: delivery, weatherCode: 61,
                                      now: now.addingTimeInterval(20), hour: 10)
        XCTAssertEqual(expired?.scene, .rain)
        XCTAssertNil(BuddyCue.select(enabled: false, delivery: delivery, weatherCode: 61, now: now))
        XCTAssertNil(BuddyCue.select(enabled: true, delivery: nil, weatherCode: nil, now: now))
    }

    @MainActor
    func testOnlyNewShelfFilesTriggerDelivery() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("photo.png")
        try Data([1]).write(to: file)
        let shelf = ShelfStore()
        var received: [(Int, BuddyDelivery.Kind)] = []
        shelf.onAdd = { count, kind in received.append((count, kind)) }
        shelf.add([file, file], origin: .screenshot)
        shelf.add([file], origin: .download)
        shelf.add([folder.appendingPathComponent("missing.txt")])
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received.first?.0, 1)
        XCTAssertEqual(received.first?.1, .screenshot)
        shelf.clear()
    }

    @MainActor
    func testRenderScenesForVisualReview() throws {
        let labels = ["平时", "收快递", "接照片", "撑伞", "戴墨镜", "围围巾", "一朵云", "摘星星"]
        let scenes = BuddyScene.allCases
        let grid = VStack(spacing: 16) {
            Text("小克小剧场 · 静态姿态预览").font(.system(size: 17, weight: .medium))
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(112)), count: 4), spacing: 16) {
                ForEach(scenes.indices, id: \.self) { index in
                    VStack(spacing: 8) {
                        BuddyCharacter(mood: .normal, scene: scenes[index], animates: false) {}
                            .frame(width: 64, height: 62)
                        Text(labels[index]).font(.system(size: 12))
                    }
                    .frame(width: 112, height: 90)
                }
            }
            HStack(spacing: 8) {
                BuddyCharacter(mood: .normal, scene: .photo, animates: false) {}.frame(width: 32, height: 30)
                Text("截图已放进暂存区").font(.system(size: 11.5))
                Spacer()
            }
            .padding(.horizontal, 12)
            .frame(width: 290, height: 34)
            .background(.black, in: RoundedRectangle(cornerRadius: 12))
        }
        .padding(20)
        .foregroundStyle(.white)
        .background(Color(red: 0.09, green: 0.10, blue: 0.12))
        .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: grid)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        let bitmap = NSBitmapImageRep(cgImage: image)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let url = URL(fileURLWithPath: "/private/tmp/fuyu-buddy-scenes.png")
        try data.write(to: url)
        XCTAssertGreaterThan(image.width, 900)
    }
}
