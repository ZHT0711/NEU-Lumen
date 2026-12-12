"""Linux source/layout contracts, NOT an Xcode build or actual iOS UI test.

Run: python3 scripts/test_native_mail_toolbar.py
The width arithmetic checks the declared indicator layout only; actual UIKit
rendering, Dynamic Type and glass navigation require simulator validation.
Uses only the Python standard library and never reads or copies private screenshots.
"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]


class NativeMailToolbarTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        services = ROOT / "NEU-Lumen/Features/Services"
        carousel = (services / "NativeServicesCarousel.swift").read_text(encoding="utf-8")
        mail = (services / "NativeMailView.swift").read_text(encoding="utf-8")
        cls.host = carousel.split("struct NativeServiceHost: View {", 1)[1].split("struct NativeServiceWebLink:", 1)[0]
        cls.scrubber = (services / "NativeServiceScrubber.swift").read_text(encoding="utf-8")
        cls.panel = (services / "NativeServiceSwitcherPanel.swift").read_text(encoding="utf-8")
        cls.mail = mail.split("struct NativeMailView: View {", 1)[1].split(
            "private enum MailWebReason:", 1)[0]
        cls.reader = mail.split("private struct NativeMailReadingView: View {", 1)[1].split(
            "/// Sending stays an explicit action", 1)[0]
        cls.model = (ROOT / "NEU-Lumen/Core/Models/NativeCampusService.swift").read_text(encoding="utf-8")
        cases = re.search(r"enum NativeCampusService[^\n]*\{\s*case ([^\n]+)", cls.model)
        cls.services = [name.strip() for name in cases.group(1).split(",")]
        cls.batch = cls.mail.split("if active {", 1)[1].split(
            '.accessibilityIdentifier("mail.batch-selection")', 1)[0]

    def test_switcher_is_in_leading_navigation_slot(self):
        body = self.host.split("var body: some View {", 1)[1]
        self.assertIn("GeometryReader { viewport in", body)
        leading = body.split("private var serviceTitle:", 1)[1].split("private var serviceScrubber", 1)[0]
        self.assertIn("ToolbarItem(placement: .topBarLeading)", leading)
        self.assertIn("serviceScrubber", leading)
        self.assertNotIn('accessibilityIdentifier("services.back")', leading)
        toolbar = body.split(".toolbar {", 1)[1]
        back = toolbar.split("ToolbarItem(placement: .topBarLeading)", 1)[1].split("if #available", 1)[0]
        self.assertIn('Button("返回", systemImage: "chevron.backward", action: onBack)', back)
        self.assertIn(".labelStyle(.iconOnly)", back)
        self.assertIn(".tint(.primary)", back)
        self.assertIn('.accessibilityIdentifier("services.back")', back)
        self.assertLess(toolbar.index('accessibilityIdentifier("services.back")'), toolbar.index("serviceTitle"))
        self.assertNotIn(".buttonStyle", back)
        self.assertNotIn(".frame(", back)
        self.assertIn("NativeServiceScrubber(selected: $selected, preview: $preview)", toolbar)
        self.assertNotIn("placement: .principal", body)
        self.assertNotIn(".safeAreaInset(edge: .top", body)
        self.assertIn('.navigationTitle("")', body)

    def test_pages_are_clipped_and_all_routes_are_retained(self):
        self.assertIn(".tabViewStyle(.page(indexDisplayMode: .never))", self.host)
        self.assertEqual(self.host.count(".frame(width: viewport.size.width, height: viewport.size.height)"), 2)
        self.assertEqual(self.host.count(".clipped()"), 2)
        self.assertNotIn(".ignoresSafeArea", self.host)
        self.assertIn("ForEach(NativeCampusService.allCases)", self.host)
        self.assertIn(".tag(service)", self.host)
        self.assertEqual(re.findall(r"case \.(\w+):", self.host), self.services)
        self.assertIn("case .mail: NativeMailView(active: active)", self.host)
        self.assertNotIn(".id(selected", self.host)

    def test_only_indicator_opens_directory_and_school_web_keeps_its_action(self):
        toolbar = self.host.split(".toolbar {", 1)[1].split(".sheet(item: $originalWeb)", 1)[0]
        self.assertEqual(toolbar.count("placement: .topBarTrailing"), 1)
        self.assertEqual(toolbar.count(".labelStyle(.iconOnly)"), 2)
        self.assertEqual(toolbar.count(".frame(minWidth: 44, minHeight: 44)"), 1)
        for token in ['Button("学校原站", systemImage: "globe")',
                      "selected.entryURL(apps: environment.repository.apps)",
                      '.accessibilityIdentifier("services.school-web")']:
            self.assertIn(token, toolbar)
        self.assertIn("PortalWebViewScreen(url: link.url)", self.host)
        self.assertIn("NativeServiceSwitcherPanel(selected: selected)", self.host)
        self.assertIn("selected = service", self.host)
        self.assertIn("control.onOpen = openSwitcher", self.scrubber)
        self.assertEqual(self.host.count("showSwitcher = true"), 1)

    def test_drag_index_uses_measured_width_not_navigation_title_width(self):
        self.assertIn("NativeServiceScrubber: UIViewRepresentable", self.scrubber)
        self.assertIn("NativeServiceScrubberControl: UIControl", self.scrubber)
        self.assertIn("func index(at x: CGFloat)", self.scrubber)
        self.assertIn("NativeServicePosition.index(at: Double(position), width: Double(bounds.width)", self.scrubber)
        self.assertIn(".frame(width: 120, height: 44", self.host)
        self.assertIn("width > 0, count > 0", self.model)

    def test_preview_and_voiceover_switching_are_preserved(self):
        for token in ["UILongPressGestureRecognizer", "hold.minimumPressDuration = 0.3", "tap.require(toFail: hold)",
                      "previewIndex = nil", "onPreview?(nil)", "selectionFeedback?.selectionChanged()",
                      "accessibilityIncrement()", "accessibilityDecrement()", "accessibilityActivate()",
                      'accessibilityIdentifier = "services.scrubber"']:
            self.assertIn(token, self.scrubber)
        self.assertIn("previewIndex != nil && !reduceMotion", self.scrubber)
        self.assertIn("CGAffineTransform(translationX: 0, y: -lift)", self.scrubber)

    def test_picker_grid_uses_uikit_reuse_and_preserves_art_and_accessibility(self):
        for token in ["UICollectionViewController", "dequeueReusableCell", "CAShapeLayer",
                      "NativeServiceCardArt(service: service)", "didSelectItemAt indexPath", "accessibilityActivate()",
                      "isAccessibilityCategory", "UIAccessibility.isReduceMotionEnabled"]:
            self.assertIn(token, self.panel)
        self.assertNotIn("UIHostingConfiguration", self.panel)
        self.assertNotIn("LazyVGrid", self.panel)

    def test_telephone_keeps_one_browser_and_renders_without_nested_browser_tools(self):
        services = ROOT / "NEU-Lumen/Features/Services"
        phone = (services / "NativeLibraryView.swift").read_text(encoding="utf-8").split("struct NativeTelephoneView: View", 1)[1]
        document = (services / "NativeServiceDocumentView.swift").read_text(encoding="utf-8")
        self.assertNotIn("PortalWebViewScreen(", phone)
        self.assertNotIn(".toolbar", phone)
        self.assertIn("browser ?? PortalBrowser()", phone)
        self.assertIn("NativeTelephoneView(active: active, browser: $telephoneBrowser)", self.host)
        self.assertIn("cached.epoch == environment.session.requestEpoch, cached.revision == browser.documentRevision", document)

    def test_dynamic_title_falls_back_to_symbol_in_bounded_toolbar(self):
        self.assertIn("title.adjustsFontForContentSizeCategory = true", self.scrubber)
        self.assertIn("title.isHidden = size.width > availableWidth || size.height > height", self.scrubber)
        self.assertIn("symbol.isHidden = !title.isHidden", self.scrubber)
        self.assertIn("UIImage(systemName: current.symbol", self.scrubber)
        self.assertIn(".fixedSize(horizontal: false, vertical: true)", self.batch)
        self.assertIn("minHeight: 44", self.batch)

    def test_service_title_has_a_noninteractive_disclosure_cue(self):
        self.assertIn('UIImage(systemName: "chevron.down"', self.scrubber)
        self.assertIn("addSubview(chevron)", self.scrubber)
        self.assertIn("chevron.isAccessibilityElement = false", self.scrubber)
        self.assertIn("chevron.isUserInteractionEnabled = false", self.scrubber)
        self.assertIn("availableWidth = bounds.width -", self.scrubber)
        self.assertIn("symbol.frame = title.frame", self.scrubber)
        self.assertIn("title.frame.minX - spacing - chevronWidth", self.scrubber)
        self.assertIn("title.frame.maxX + spacing", self.scrubber)

    def test_indicator_width_arithmetic_on_narrow_screens(self):
        # This is a layout arithmetic model, not executed Swift or pixel evidence.
        gap = int(re.search(r"segmentGap: CGFloat = (\d+)", self.scrubber).group(1))
        for width in (240, 320, 375, 402, 430, 744):
            with self.subTest(width=width):
                available = 120
                pill = (available - gap * (len(self.services) - 1)) / len(self.services)
                self.assertGreater(pill, 0)
                self.assertAlmostEqual(pill * len(self.services) + gap * (len(self.services) - 1), available)

    def test_batch_entry_is_in_list_not_parent_toolbar(self):
        self.assertIn("List {\n            Section {\n                if active {", self.mail)
        self.assertNotIn(".toolbar", self.mail)
        self.assertIn('Label(selecting ? "完成选择" : "批量操作"', self.batch)
        self.assertIn('systemImage: selecting ? "checkmark.circle" : "checklist"', self.batch)
        self.assertIn("selecting.toggle(); selection = []", self.batch)
        self.assertIn(".disabled(!selecting && (store.messages.isEmpty || store.busy || store.loadingWeb))", self.batch)
        self.assertIn("selection.count", self.batch)

    def test_service_switch_does_not_reset_mail_selection(self):
        self.assertIn('@State private var selection = Set<String>()', self.mail)
        self.assertNotIn("onChange(of: active)", self.mail)
        self.assertNotIn(".id(active", self.mail)
        self.assertIn("selection.formIntersection(Set(messages.map(\\.id)))", self.mail)
        self.assertIn("let ids = selection", self.mail)
        self.assertIn("store.update(ids, mutation: mutation)", self.mail)
        self.assertIn("selectedMessage = message", self.mail)
        self.assertIn(".sheet(item: $selectedMessage", self.mail)

    def test_batch_mutations_and_bottom_selection_bar_are_retained(self):
        self.assertIn(".safeAreaInset(edge: .bottom)", self.mail)
        for mutation in [".read(true)", ".read(false)", ".flagged(true)", ".flagged(false)", ".move(folder.id)"]:
            self.assertIn("updateSelection(" + mutation + ")", self.mail)
        self.assertIn("Set(store.messages.map(\\.id))", self.mail)
        self.assertIn(".confirmationDialog", self.mail)

    def test_reading_toolbars_and_reply_navigation_remain_separate(self):
        for token in ['.navigationTitle("邮件")', 'ToolbarItem(placement: .topBarLeading)',
                      'Menu("邮件操作", systemImage: "ellipsis.circle")',
                      'ToolbarItemGroup(placement: .bottomBar)', 'Button("上一封"',
                      'Button("下一封"', 'web = .reply(message.id, "reply")',
                      'web = .reply(message.id, "replyall")', 'web = .reply(message.id, "forward")']:
            self.assertIn(token, self.reader)
        self.assertNotIn("mail.batch-selection", self.reader)
        self.assertIn(".privacySensitive()", self.mail)

    def test_only_title_glass_is_removed_with_an_ios17_fallback(self):
        self.assertIn("if #available(iOS 26.0, *)", self.host)
        self.assertIn("serviceTitle.sharedBackgroundVisibility(.hidden)", self.host)
        self.assertIn("} else {\n                serviceTitle", self.host)
        for source in (self.host, self.scrubber, self.batch):
            for api in (".glassEffect", ".toolbarBackgroundVisibility"):
                self.assertNotIn(api, source)


if __name__ == "__main__":
    unittest.main()
