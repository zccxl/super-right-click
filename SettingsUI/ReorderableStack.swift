import SwiftUI

/// 竖着排的一列，按住任意一行就能拖到新位置，其他行随时让开。
/// 「菜单项」的预览和「常用目录」都用它；每行高度可以不同。
struct ReorderableStack<ID: Hashable, Row: View>: View {
    struct Item: Equatable {
        let id: ID
        let height: CGFloat
    }

    let items: [Item]
    /// 拖到第几位
    let onMove: (ID, Int) -> Void
    @ViewBuilder let row: (ID, _ isLifted: Bool) -> Row

    private struct Drag: Equatable {
        let id: ID
        let distance: CGFloat
    }
    /// 手势中途被打断时系统会自动清空，不会有一行卡在半空
    @GestureState private var drag: Drag?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let order = arranged
        ZStack(alignment: .topLeading) {
            ForEach(items, id: \.id) { item in
                let isLifted = drag?.id == item.id
                row(item.id, isLifted)
                    .frame(height: item.height)
                    .frame(maxWidth: .infinity)
                    .offset(y: isLifted ? liftedTop(item) : top(of: item.id, in: order))
                    .zIndex(isLifted ? 1 : 0)
                    // 被拖的那行要紧跟鼠标，只有让开的行才需要动画
                    .transaction { if isLifted { $0.animation = nil } }
                    .gesture(dragging(item))
            }
        }
        .frame(height: items.reduce(0) { $0 + $1.height }, alignment: .top)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: order)
    }

    private func dragging(_ item: Item) -> some Gesture {
        // 用全局坐标：行本身在动，按它自己的坐标算会抖
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($drag) { value, state, _ in
                state = Drag(id: item.id, distance: value.translation.height)
            }
            .onEnded { value in
                let index = targetIndex(of: item, distance: value.translation.height)
                if items.firstIndex(of: item) != index { onMove(item.id, index) }
            }
    }

    // MARK: 位置计算

    private var arranged: [Item] {
        guard let drag, let item = items.first(where: { $0.id == drag.id }) else { return items }
        var order = items.filter { $0 != item }
        order.insert(item, at: targetIndex(of: item, distance: drag.distance))
        return order
    }

    private func top(of id: ID, in order: [Item]) -> CGFloat {
        order.prefix { $0.id != id }.reduce(0) { $0 + $1.height }
    }

    /// 跟着鼠标走，但不超出这一列
    private func liftedTop(_ item: Item) -> CGFloat {
        let total = items.reduce(0) { $0 + $1.height }
        return min(max(top(of: item.id, in: items) + (drag?.distance ?? 0), -4), total - item.height + 4)
    }

    /// 离哪个空位最近就放到哪一位
    private func targetIndex(of item: Item, distance: CGFloat) -> Int {
        let wanted = top(of: item.id, in: items) + distance
        var gaps: [CGFloat] = [0]
        for other in items where other != item { gaps.append(gaps.last! + other.height) }
        return gaps.indices.min { abs(gaps[$0] - wanted) < abs(gaps[$1] - wanted) } ?? 0
    }
}
