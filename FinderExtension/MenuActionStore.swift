/// 访达通过 tag 回传操作。连续请求的几份菜单可能同时可用，按整份菜单淘汰旧选区。
struct MenuActionStore {
    private var menus: [[Int: ActionInfo]] = [[:]]
    private var nextTag = 1
    private let menuLimit = 8

    mutating func beginMenu() {
        guard menus.last?.isEmpty == false else { return }
        if menus.count == menuLimit { menus.removeFirst() }
        menus.append([:])
    }

    mutating func register(_ action: ActionInfo) -> Int {
        let tag = nextTag
        nextTag += 1
        menus[menus.count - 1][tag] = action
        return tag
    }

    mutating func take(_ tag: Int) -> ActionInfo? {
        for index in menus.indices.reversed() {
            if let action = menus[index].removeValue(forKey: tag) { return action }
        }
        return nil
    }
}
