import Foundation

// swiftc -swift-version 6 Toolbox/Tools/Clipboard/ClipboardItem.swift Tests/ClipboardListTests.swift -o build/ClipboardListTests && build/ClipboardListTests
// 只测列表的排序、搜索和删除后的选中，不读写系统剪贴板。
@main
struct ClipboardListTests {
    static func main() {
        // 按最近使用的时间排：最近的在前，其中第三条置顶。
        let texts = ["刚复制的", "第二条", "置顶的", "最旧的"]
        var items = texts.map { ClipboardItem(kind: .text, text: $0) }
        items[2].isPinned = true

        let shown = items.visible(matching: "")
        precondition(shown.map(\.text) == ["置顶的", "刚复制的", "第二条", "最旧的"])
        // 默认选中取没排过序的第一条，所以是刚复制的，不是显示在最上面的置顶那条。
        precondition(items.first?.text == "刚复制的" && shown.first?.text == "置顶的")

        precondition(items.visible(matching: " 的 ").map(\.text) == ["置顶的", "刚复制的", "最旧的"])
        precondition(items.visible(matching: "没有这条").isEmpty)
        let mixed = items + [ClipboardItem(kind: .image)]
        precondition(mixed.visible(matching: "图片").map(\.kind) == [.image])

        // 删掉一条后选中下面那条；删最后一条选上面的；只剩一条时没有可选的。
        precondition(shown.neighbor(of: shown[1].id) == shown[2].id)
        precondition(shown.neighbor(of: shown[3].id) == shown[2].id)
        precondition([shown[0]].neighbor(of: shown[0].id) == nil)
        precondition(shown.neighbor(of: UUID()) == shown[0].id)
        print("ClipboardListTests passed")
    }
}
