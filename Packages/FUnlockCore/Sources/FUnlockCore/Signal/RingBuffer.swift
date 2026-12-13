// RingBuffer.swift
// 固定容量环形数组，O(1) 存取，无内存搬运

import Foundation

public struct RingBuffer<T> {
    private var buffer: [T?]
    private var head: Int = 0      // 下一个写入位置
    public private(set) var count: Int = 0
    public let capacity: Int

    public init(capacity: Int) {
        precondition(capacity > 0, "RingBuffer capacity must be positive")
        self.capacity = capacity
        self.buffer = [T?](repeating: nil, count: capacity)
    }

    /// 追加元素；满时自动覆盖最旧的
    public mutating func append(_ element: T) {
        buffer[head] = element
        head = (head + 1) % capacity
        if count < capacity { count += 1 }
    }

    /// 按时间顺序读取（从最旧到最新）
    public subscript(index: Int) -> T {
        precondition(index >= 0 && index < count, "RingBuffer index out of range")
        let start = (head - count + capacity) % capacity
        let actual = (start + index) % capacity
        return buffer[actual]!
    }

    /// 替换最后一个元素（为空时无操作）
    public mutating func replaceLast(_ element: T) {
        guard count > 0 else { return }
        let lastIndex = (head - 1 + capacity) % capacity
        buffer[lastIndex] = element
    }

    /// 清空
    public mutating func clear() {
        buffer = [T?](repeating: nil, count: capacity)
        head = 0
        count = 0
    }

    /// 转为有序数组（最旧在前）
    public func toArray() -> [T] {
        var result = [T]()
        result.reserveCapacity(count)
        let start = (head - count + capacity) % capacity
        for i in 0..<count {
            result.append(buffer[(start + i) % capacity]!)
        }
        return result
    }
}

extension RingBuffer: Sendable where T: Sendable {}