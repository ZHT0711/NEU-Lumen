import AppKit
import Foundation
import CoreGraphics
import ImageIO
import Vision

// The fixture app itself only displays ProgressView. NEU TEST can be visible here
// only if SpringBoard actually expanded the WidgetKit presentation above Settings.
guard CommandLine.arguments.count == 3 else { fatalError("Expected screenshot and source kind") }
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let kind = CommandLine.arguments[2]
let request = VNRecognizeTextRequest()
request.recognitionLevel = .accurate
request.recognitionLanguages = ["zh-Hans", "en-US"]
request.usesLanguageCorrection = false
if !kind.hasPrefix("screen:") {
    request.regionOfInterest = CGRect(x: 0, y: 0.65, width: 1, height: 0.35)
}
try VNImageRequestHandler(url: url).perform([request])
let rows = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
let text = rows.joined(separator: " ")
let normalized = text.replacingOccurrences(of: " ", with: "")
if kind.hasPrefix("screen:") {
    let screen = String(kind.dropFirst("screen:".count))
    let expected: [String: [String]] = [
        "haptics-about": ["关于", "感受心跳"],
        "haptics-ocean": ["海洋之心", "停止海浪"],
        "haptics-credits": ["鸣谢", "感受心跳", "Pathly"],
        "haptics-about-ax": ["关于", "NEU-Lumen", "版本"],
        "services": ["服务大厅", "搜索服务和应用", "校园服务", "应用目录", "学习与生活", "学业查询", "办事大厅", "成绩分析", "校园资源", "WebVPN", "校园资讯"],
        "services-art": ["切换服务", "当前", "学业查询", "办事大厅", "校园日程", "校园地图"],
        "grades": ["学习", "成绩"],
        "mooc": ["学习", "作业"],
        "chaoxing": ["学习", "作业"],
        "services-directory": ["服务大厅", "应用目录", "服务分类"],
        "native-electricity": ["缴费大厅", "宿舍电费", "查询并记住房间"],
        "native-bills": ["缴费大厅", "校园卡月流水", "刷新所选月份"],
        "native-analysis": ["成绩概览", "分数分布"],
        "academic-center": ["学业查询", "成绩与绩点", "教学安排"],
        "profile": ["走进东大", "南湖校区", "浑南校区"],
        "native-map": ["校园地图", "楼内导航", "教学楼"],
        "campus-journey": ["跨楼路线", "起点建筑", "终点建筑"],
        "indoor-navigation": ["楼内导航", "校区与教学楼", "起点与终点", "A102"],
        "indoor-points": ["一号楼", "起点", "楼门平面图", "本层电梯位置"],
        "indoor-route": ["楼内导航", "导航路线", "合成楼层图"],
        "native-library": ["图书馆", "馆藏书刊检索", "我的借阅与续借"],
        "native-telephone": ["查询条件", "合成部门", "合成办公室", "00000000"],
        "card": ["校园卡", "校园卡余额", "校园卡充值", "月流水"],
        "native-payment": ["缴费大厅", "校园卡余额", "充值网费"],
        "native-vpn": ["WebVPN", "访问状态", "资源目录"],
        "native-affairs": ["办事大厅", "我的在办事项"],
        "native-mail": ["学校邮", "收件箱"],
        "native-news": ["校园资讯", "资讯频道"],
        "native-agenda": ["校园日程", "查看日期"],
        "native-downloads": ["下载中心", "已完成"],
        "notifications": ["提醒与通知", "后台自动刷新"],
        "academic-services": ["全部教务功能", "合成学籍信息查询", "合成考试报名"],
        "academic-exams": ["考试安排", "合成考试"],
    ]
    guard let terms = expected[screen], terms.allSatisfy({ normalized.contains($0) }) else {
        fatalError("Screenshot content missing for " + screen + "; OCR: " + text)
    }
    let serviceTitles = ["academic-center": "学业查询", "native-analysis": "成绩分析", "native-downloads": "下载中心"]
    if let expectedTitle = serviceTitles[screen] {
        let titles = (request.results ?? []).filter { observation in
            guard observation.boundingBox.midY > 0.86 else { return false }
            let candidates = observation.topCandidates(3).map { $0.string.replacingOccurrences(of: " ", with: "") }
            // Vision on the macOS 26 runner read 成 as 咸 in the iOS 27 navigation
            // font. Match this observed variant only in the analysis header.
            // ServiceCatalog checks the exact label used by the production view.
            return candidates.contains { candidate in
                candidate.contains(expectedTitle) ||
                    (screen == "native-analysis" && candidate.contains("咸绩分析"))
            }
        }
        guard titles.count == 1, let title = titles.first, title.boundingBox.midX < 0.55 else {
            fatalError("Service header title is duplicated, missing or not in the leading switcher: " + screen + "; OCR: " + text)
        }
        print("PASS: exactly one rendered leading service title " + expectedTitle)
        if screen == "academic-center" {
            guard let row = (request.results ?? []).first(where: {
                $0.topCandidates(1).first?.string.replacingOccurrences(of: " ", with: "").contains("成绩与绩点") == true
            }) else { fatalError("Could not locate the first academic card in the screenshot") }
            try verifyAcademicScreenshot(at: url, header: title.boundingBox, firstRow: row.boundingBox)
        }
    }
    if screen == "native-mail" {
        // Measured Vision text bounds from THIS simulator image, not source arithmetic.
        // Vision can confuse the bold final 箱 glyph; the exact title is executed in
        // ServiceCatalog tests, while OCR uses its stable prefix for geometry only.
        // In the old layout, the batch label occupied the navigation title's row.
        let boxes = (request.results ?? []).compactMap { observation -> (text: String, rect: CGRect)? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return (candidate.string.replacingOccurrences(of: " ", with: ""), observation.boundingBox)
        }
        guard let title = boxes.first(where: { $0.text.contains("学校邮") })?.rect,
              let batch = boxes.first(where: { $0.text.contains("批量操作") })?.rect,
              title.midX < 0.55,
              batch.maxY + 0.005 < title.minY else {
            fatalError("Mail navigation, switcher and batch rows overlap or are missing; OCR: " + text)
        }
        print("PASS: actual mailbox leading title/switcher and batch text bounds are separated")
    }
    if screen == "native-affairs" {
        try verifyAffairsCards(at: url, observations: request.results ?? [])
    }
    print("PASS: rendered screenshot content " + screen)
} else {
let letters = text.uppercased().filter(\.isLetter)
// 65 means a valid screenshot lacks the required content. Decode/Vision failures
// still fail the whole job; only this explicit mismatch can advance to another frame.
func missingIslandContent(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(65)
}
if kind == "island-background" {
    guard !letters.contains("NEUTEST"), text.localizedCaseInsensitiveContains("Settings") || text.contains("设置") else {
        missingIslandContent("Expected Settings without an expanded fixture activity; OCR: " + text)
    }
    print("PASS: Settings background before the system island update")
    exit(0)
}
guard letters.contains("NEUTEST") else { missingIslandContent("System expanded title missing; OCR: " + text) }
let expected = kind == "nextCourse" ? "距上课" : kind == "custom" ? "距截止" : "剩余电量"
guard text.replacingOccurrences(of: " ", with: "").contains(expected) else {
    missingIslandContent("System expanded metric missing or clipped: " + expected + "; OCR: " + text)
}
print("PASS: actual system expanded \(kind); title and metric visible above Settings; simulator synthetic data")
}

private func verifyAcademicScreenshot(at url: URL, header: CGRect, firstRow: CGRect) throws {
    guard let bitmap = NSBitmapImageRep(data: try Data(contentsOf: url)) else {
        fatalError("Could not read the academic screenshot")
    }
    let width = bitmap.pixelsWide
    let height = CGFloat(bitmap.pixelsHigh)
    func brightness(x: Int, y: Int) -> CGFloat {
        pixelBrightness(in: bitmap, x: x, y: y)
    }

    // Vision uses a bottom-left origin. The bottom of the title is near both toolbar button centers.
    let toolbarY = Int((1 - header.minY) * height)
    let toolbarBackground = brightness(x: width / 2, y: toolbarY)
    func buttonWidth(in span: Range<Int>) -> Int? {
        let outline = span.filter { abs(brightness(x: $0, y: toolbarY) - toolbarBackground) > 0.035 }
        guard let first = outline.first, let last = outline.last else { return nil }
        return last - first + 1
    }
    let titleStart = Int(header.minX * CGFloat(width))
    guard let back = buttonWidth(in: 0 ..< max(0, titleStart - width / 100)),
          let globe = buttonWidth(in: (width * 3 / 4) ..< width),
          globe >= width / 12, globe <= width / 8,
          abs(back - globe) <= globe / 7 else {
        fatalError("Academic toolbar back and globe buttons should have comparable rendered widths")
    }
    print("PASS: academic toolbar buttons measure \(back) px (back) and \(globe) px (globe)")

    let rowY = Int((1 - firstRow.midY) * height)
    let card = brightness(x: width / 2, y: rowY)
    let edgePixels = 0 ..< width / 8
    guard card > 0.98,
          let left = edgePixels.first(where: { brightness(x: $0, y: rowY) >= card - 0.02 }),
          let right = edgePixels.first(where: { brightness(x: width - 1 - $0, y: rowY) >= card - 0.02 }),
          min(left, right) >= width / 32 else {
        fatalError("Academic card must have visible page background on both sides")
    }
    print("PASS: academic card screenshot shows \(left) px on the left and \(right) px on the right")
}

private func verifyAffairsCards(at url: URL, observations: [VNRecognizedTextObservation]) throws {
    guard let bitmap = NSBitmapImageRep(data: try Data(contentsOf: url)) else {
        fatalError("Could not read the affairs screenshot")
    }
    let width = bitmap.pixelsWide
    for label in ["办事服务中心", "更新于"] {
        guard let row = observations.first(where: { observation in
            observation.topCandidates(3).contains { $0.string.replacingOccurrences(of: " ", with: "").contains(label) }
        }) else { fatalError("Could not locate the affairs card row: " + label) }
        let y = Int((1 - row.boundingBox.midY) * CGFloat(bitmap.pixelsHigh))
        let card = pixelBrightness(in: bitmap, x: width * 3 / 4, y: y)
        func isCard(x: Int) -> Bool { abs(pixelBrightness(in: bitmap, x: x, y: y) - card) < 0.025 }
        let edge = 0 ..< width / 8
        guard let left = edge.first(where: { isCard(x: $0) }),
              let right = edge.first(where: { isCard(x: width - 1 - $0) }),
              min(left, right) >= width / 32, abs(left - right) <= width / 100 else {
            fatalError("Affairs card lacks symmetric page margins: " + label + " in " + url.lastPathComponent)
        }
        print("PASS: \(url.lastPathComponent) \(label) has \(left) px left and \(right) px right")
    }
}

private func pixelBrightness(in bitmap: NSBitmapImageRep, x: Int, y: Int) -> CGFloat {
    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return 0 }
    return (color.redComponent + color.greenComponent + color.blueComponent) / 3
}
