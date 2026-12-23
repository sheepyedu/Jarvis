import Foundation
#if JARVIS_MAIL_FIXTURE
import SwiftUI
#endif

// Official provider / support references checked for the suggestions and the client-auth flows.
// https://service.mail.qq.com/detail/123/141
// https://consumer.huawei.com/cn/support/content/zh-cn16108643/
// https://help.mail.126.com/faqDetail.do?code=d7a5dc8471cd0c0e8b4b8f4f8e49998b374173cfe9171305fa1ce630d7f67ac286624f309a1a7089
// https://help.mail.126.com/faqDetail.do?code=d7a5dc8471cd0c0e8b4b8f4f8e49998b374173cfe9171305fa1ce630d7f67ac2a5feb28b66796d3b
// https://support.apple.com/zh-cn/102525
// https://support.apple.com/zh-cn/118230
// https://support.google.com/mail/answer/7126229?hl=zh-Hans
// https://support.microsoft.com/zh-cn/outlook/pop-imap-and-smtp-settings-for-outlook-com
// https://support.microsoft.com/zh-cn/outlook/add-your-outlook-com-account-in-outlook-for-windows
// Mozilla Thunderbird's public ISPDB entries used to cross-check the server and port.
// https://autoconfig.thunderbird.net/v1.1/qq.com
// https://autoconfig.thunderbird.net/v1.1/163.com
// https://autoconfig.thunderbird.net/v1.1/126.com
// https://autoconfig.thunderbird.net/v1.1/yeah.net
// https://autoconfig.thunderbird.net/v1.1/icloud.com
// https://autoconfig.thunderbird.net/v1.1/gmail.com
// https://autoconfig.thunderbird.net/v1.1/outlook.com
@main @MainActor enum IMAPAccountChecks {
    static func main() async throws {
        typealias Form = IMAPAccountForm
        var form = Form()
        let sources = ["qq.com":"imap.qq.com","163.com":"imap.163.com","126.com":"imap.126.com","yeah.net":"imap.yeah.net",
                       "icloud.com":"imap.mail.me.com","me.com":"imap.mail.me.com","mac.com":"imap.mail.me.com"]
        for (domain,host) in sources {
            let username = "Demo+" + "mail@" + domain.uppercased()
            form.changeUser(username)
            precondition(form.host == host && form.canEnterPassword && form.password.isEmpty)
            precondition(form.review == nil && !form.custom)
            precondition(form.provider?.settings.scheme == "https")
            form.changePassword("synthetic")
            guard let check = form.review else { preconditionFailure() }
            precondition(check.login == (host=="imap.mail.me.com" ? "Demo+mail" : username) && check.address == username)
            guard case .imap(let actual,let login,let password) = form.confirmed(check)
            else { preconditionFailure() }
            precondition(actual == host && login == check.login && password == "synthetic")
            precondition(form.password.isEmpty && form.confirmed(check) == nil)
        }
        print("PASS seven exact IMAP domains, case folding, address and Apple login, single-use confirmation")
        for name in ["bad@other.qq.com","bad@qq.com.org","bad@163.comm","bad@@126.com","@me.com","bad@me.com.",
                     "bad@qq。com","bad@QQ.com "," bad@qq.com","bad@iCloud.com@invalid", "bad@notgmail.com","demo"] {
            form.changeUser(name)
            precondition(form.host.isEmpty && form.provider == nil && form.review == nil)
        }
        for name in ["gmail.com","googlemail.com","outlook.com","hotmail.com","live.com","msn.com"] {
            form.changeUser("user@"+name)
            precondition(form.browserRoute == (name.contains("g") ? .gmail : .outlook))
            form.changeHost("imap.example.org")
            form.changePassword("synthetic")
            precondition(!form.canEnterPassword && form.review == nil && form.password.isEmpty)
        }
        print("PASS misleading suffixes, multiple @, whitespace, confusable periods, dedicated OAuth routes")
        form.changeUser("user@icloud.com")
        form.changePassword("synthetic")
        let appleCheck = form.review!
        form.changeFullAddress(true)
        precondition(form.password.isEmpty && form.login=="user@icloud.com" && form.confirmed(appleCheck) == nil)
        form.changeUser("test@qq.com")
        form.changePassword("synthetic")
        let verified = form.review!
        form.changeHost("mail.example.org")
        precondition(form.custom && form.password.isEmpty)
        form.changePassword("synthetic")
        precondition(form.confirmed(verified) == nil && form.review?.custom == true)
        form.changeHost("imap.qq.com")
        form.changePassword("synthetic")
        precondition(form.confirmed(verified) == nil)
        form.changeUser("another@qq.com")
        precondition(form.password.isEmpty && form.host == "imap.qq.com")
        form.changePassword("synthetic")
        let predecessor = form.review!
        form.changeUser("another@126.com")
        precondition(form.password.isEmpty && form.host == "imap.126.com" && form.confirmed(predecessor) == nil)
        form.changeUser("manual")
        for host in ["imap.gmail.com","outlook.office365.com","imap-mail.outlook.com"] {
            form.changeHost(host)
            precondition(form.browserRoute != nil && !form.canEnterPassword)
        }
        for host in ["imap","127.0.0.1","imap.qq.com:993","https://mail.example.com","imap..example","imap.bad-","a\n.ex"] {
            form.changeHost(host)
            precondition(!form.canEnterPassword && form.review == nil)
        }
        form.changeHost("mail.example.com")
        form.changePassword("   ")
        precondition(form.review == nil)
        form.changePassword("wrong\nvalue")
        precondition(form.review == nil)
        form.changePassword(String(repeating:"a",count:8192))
        precondition(form.review == nil)
        form.changePassword("synthetic")
        precondition(form.custom && form.review?.login == "manual")
        let expired = form.review!
        form.changePassword("other")
        precondition(form.confirmed(expired) == nil)
        print("PASS custom host, secret reset after host/account/login changes, stale approval, invalid transport rejection")
        #if JARVIS_MAIL_FIXTURE
        try await render()
        #endif
    }
    #if JARVIS_MAIL_FIXTURE
    static func render() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        guard let dir=ProcessInfo.processInfo.environment["JARVIS_SYNTHETIC_FIXTURE"],
              home == URL(fileURLWithPath:dir).resolvingSymlinksInPath().appendingPathComponent("home").path else { exit(64) }
        let _ = NSApplication.shared
        let app = JarvisStore(dataFolder:URL(fileURLWithPath:home).appendingPathComponent("desk"))
        let window=NSWindow(contentRect:.init(x:0,y:0,width:420,height:450),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        window.appearance = NSAppearance(named:.aqua)
        let out=URL(fileURLWithPath:dir).appendingPathComponent("out")
        for (name,user) in [("mailbox",""),("qq","sample@qq.com"),("netease","sample@163.com"),
                           ("icloud","sample@icloud.com"),("gmail","sample@gmail.com"),("outlook","sample@outlook.com"),
                           ("manual","user@example.org"),("english","sample@icloud.com")] {
            app.english = name=="english"
            var draft=IMAPAccountForm()
            draft.changeUser(user)
            if name == "manual" {draft.changeHost("imap.example.org")}
            precondition(draft.password.isEmpty && draft.review == nil)
            let fixture=ConnectorIMAP.fixture(draft)
            let view=NSHostingView(rootView:fixture.background(Color(nsColor:.windowBackgroundColor))
                .environment(\.colorScheme,.light).environment(\.controlActiveState,.active).environment(\.locale,app.locale)
                .environmentObject(app))
            window.contentView=view
            try await Task.sleep(for:.milliseconds(120))
            view.layoutSubtreeIfNeeded()
            let size=NSSize(width:420,height:ceil(view.fittingSize.height))
            precondition(size.height>175 && size.height<=585 && abs(view.fittingSize.width-size.width)<1)
            window.setContentSize(size)
            view.frame=NSRect(origin:.zero,size:size)
            try await Task.sleep(for:.milliseconds(130))
            view.layoutSubtreeIfNeeded()
            precondition(!window.isVisible && view.bounds.size == size)
            let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:840,pixelsHigh:Int(size.height*2),bitsPerSample:8,
                samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
            rep.size = size
            window.effectiveAppearance.performAsCurrentDrawingAppearance{view.cacheDisplay(in:view.bounds,to:rep)}
            let png=rep.representation(using:.png,properties:[:])!
            precondition(png.count>16000)
            try png.write(to:out.appendingPathComponent(name+".png"))
            window.contentView=nil
        }
        print("PASS eight hidden-window fixtures with zero credentials and no real account submissions")
    }
    #endif
}
