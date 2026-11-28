//
//  MouseProtocol.swift
//  BLEMouse
//
//  协议常量与帧编码器。严格对齐 docs/PROTOCOL.md（协议 v1）：
//  帧 = 0xA5 + 0x01 + 若干 TLV；多字节整数一律小端序；单帧上限 120 字节。
//

import Foundation
import CoreBluetooth

/// 协议命名空间：UUID 与全局常量
enum MouseProtocol {

    /// 主服务（primary）
    static let serviceUUID = CBUUID(string: "E7A1B2C3-D4E5-4F60-8A9B-0C1D2E3F4A5B")
    /// TX：手机 → 电脑，事件流（notify）
    static let txUUID = CBUUID(string: "E7A1B2C3-D4E5-4F60-8A9B-0C1D2E3F4A5C")
    /// RX：电脑 → 手机，命令（write / writeWithoutResponse）
    static let rxUUID = CBUUID(string: "E7A1B2C3-D4E5-4F60-8A9B-0C1D2E3F4A5D")
    /// INFO：设备信息（read）
    static let infoUUID = CBUUID(string: "E7A1B2C3-D4E5-4F60-8A9B-0C1D2E3F4A5E")

    /// 帧头 magic
    static let magic: UInt8 = 0xA5
    /// 协议版本
    static let protocolVersion: UInt8 = 1

    /// 单帧总长度上限（协议规定）
    static let maxFrameBytes = 120

    /// 广播名称（接收端仅作兜底，主要按服务 UUID 匹配）
    static let advertisedName = "BLEMouse"

    /// INFO 特征固定前缀后缀
    static let infoPrefix = "BLEMouse|v1|"
    static let appVersion = "1.0.0"

    /// TLV 事件类型
    enum EventType: UInt8 {
        case move = 0x01
        case buttons = 0x02
        case click = 0x03
        case scroll = 0x04
        case heartbeat = 0x05
        case text = 0x06
        case command = 0x07
    }

    /// 电脑 → 手机方向（RX）的命令值
    enum Command: UInt8 {
        case ping = 0x01
    }
}

/// 鼠标按键位：与协议里 BUTTONS 的 mask / CLICK 的 button 取值完全一致
enum MouseButton: UInt8 {
    case left = 0x01
    case right = 0x02
    case middle = 0x04
}

/// 一条待发送的鼠标事件（与 TLV 一一对应）
enum MouseEvent {
    case move(dx: Int16, dy: Int16)
    case buttons(mask: UInt8)
    case click(button: UInt8)
    case scroll(dx: Int8, dy: Int8)
    case heartbeat(uptime: UInt32, battery: Int8)
    case text(String)
}

/// 帧编码器：把事件列表编码成若干「完整帧」
enum FrameEncoder {

    /// 一帧编码结果：帧数据 + 本帧包含的事件条数
    /// （事件条数供发送方在 updateValue 失败时精确回滚未发送的事件）
    struct EncodedFrame {
        let data: Data
        let eventCount: Int
    }

    /// 把事件列表编码成若干帧，每帧总长度不超过 maxBytes；TLV 不会被拆开。
    /// 空数组返回空数组。
    static func encodeChunks(_ events: [MouseEvent], maxBytes: Int) -> [Data] {
        return encodeFrames(events, maxBytes: maxBytes).map { $0.data }
    }

    /// 把事件列表编码成带事件计数的帧（内部发送逻辑用）
    static func encodeFrames(_ events: [MouseEvent], maxBytes: Int) -> [EncodedFrame] {
        guard !events.isEmpty else { return [] }
        // 至少容纳「A5 01」两个字节；同时不超过协议上限 120
        let limit = min(max(maxBytes, 2), MouseProtocol.maxFrameBytes)

        var frames: [EncodedFrame] = []
        var current = Data([MouseProtocol.magic, MouseProtocol.protocolVersion])
        var currentCount = 0

        for event in events {
            let tlv = encodeTLV(event)
            guard !tlv.isEmpty else { continue }

            if current.count + tlv.count > limit {
                // 当前帧放不下：先把已有帧收尾（只有包含过 TLV 才交付）
                if currentCount > 0 {
                    frames.append(EncodedFrame(data: current, eventCount: currentCount))
                }
                current = Data([MouseProtocol.magic, MouseProtocol.protocolVersion])
                currentCount = 0
                // 单个 TLV 就超过单帧上限：无法发送，跳过（协议中 TEXT ≤ 64 字节，实际不会发生）
                if tlv.count + 2 > limit {
                    continue
                }
            }
            current.append(tlv)
            currentCount += 1
        }

        if currentCount > 0 {
            frames.append(EncodedFrame(data: current, eventCount: currentCount))
        }
        return frames
    }

    /// 调试用：把所有事件编码进单一帧；为空或超过 120 字节返回 nil
    static func encodeFrame(_ events: [MouseEvent]) -> Data? {
        guard !events.isEmpty else { return nil }
        var data = Data([MouseProtocol.magic, MouseProtocol.protocolVersion])
        for event in events {
            data.append(encodeTLV(event))
        }
        guard data.count <= MouseProtocol.maxFrameBytes else { return nil }
        return data
    }

    // MARK: - TLV

    private static func encodeTLV(_ event: MouseEvent) -> Data {
        switch event {
        case let .move(dx, dy):
            var payload = Data()
            payload.appendLittleEndian(UInt16(bitPattern: dx))
            payload.appendLittleEndian(UInt16(bitPattern: dy))
            return makeTLV(type: .move, payload: payload)

        case let .buttons(mask):
            return makeTLV(type: .buttons, payload: Data([mask]))

        case let .click(button):
            return makeTLV(type: .click, payload: Data([button]))

        case let .scroll(dx, dy):
            // int8 直接按补码取字节，接收端按 Int8 解释
            return makeTLV(type: .scroll, payload: Data([UInt8(bitPattern: dx), UInt8(bitPattern: dy)]))

        case let .heartbeat(uptime, battery):
            var payload = Data()
            payload.appendLittleEndian(uptime)
            payload.append(UInt8(bitPattern: battery))
            return makeTLV(type: .heartbeat, payload: payload)

        case let .text(string):
            return makeTLV(type: .text, payload: textPayload(string))
        }
    }

    /// 组装 TLV：type(1) + len(1) + payload
    private static func makeTLV(type: MouseProtocol.EventType, payload: Data) -> Data {
        var data = Data()
        data.append(type.rawValue)
        // 所有事件的 payload 长度都远小于 255（TEXT 会被裁剪到 ≤ 64）
        data.append(UInt8(payload.count))
        data.append(payload)
        return data
    }

    /// 文本负载：最多 64 字节，按 Character 边界裁剪，避免把 UTF-8 码点截断
    private static func textPayload(_ text: String) -> Data {
        let limit = 64
        guard text.utf8.count > limit else { return Data(Array(text.utf8)) }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(limit)
        for character in text {
            let characterBytes = Array(String(character).utf8)
            if bytes.count + characterBytes.count > limit { break }
            bytes.append(contentsOf: characterBytes)
        }
        return Data(bytes)
    }
}

/// 小端序追加辅助
private extension Data {
    mutating func appendLittleEndian(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func appendLittleEndian(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
