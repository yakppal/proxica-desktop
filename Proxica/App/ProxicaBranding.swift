import AppKit

/// Runtime rebranding of upstream UI that comes from Ghostty's XIBs.
///
/// Upstream menu titles say "Ghostty". Editing the XIBs would add patches
/// that conflict on every update, so the titles are rewritten here after
/// launch instead.
enum ProxicaBranding {
    static let appName = "Proxica"

    /// Help › Proxica Help. The product site until Proxica has its own
    /// help pages.
    static let helpURL = URL(string: "https://proxica.ai")!
    // TODO: Help › Report an Issue… once there is a public issue tracker.

    /// Ghostty's license (vendor/ghostty/LICENSE), shown in
    /// Help › Acknowledgements as the MIT License requires.
    static let ghosttyLicense = """
    MIT License

    Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors

    Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
    """

    /// SQLCipher's license (Community Edition, BSD-style), shown in
    /// Help › Acknowledgements as it requires. SQLite itself is public domain.
    static let sqlcipherLicense = """
    Copyright (c) 2025, ZETETIC LLC
    All rights reserved.

    Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:
        * Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
        * Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.
        * Neither the name of the ZETETIC LLC nor the names of its contributors may be used to endorse or promote products derived from this software without specific prior written permission.

    THIS SOFTWARE IS PROVIDED BY ZETETIC LLC ''AS IS'' AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL ZETETIC LLC BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
    """

    static func apply() {
        guard let mainMenu = NSApp.mainMenu else { return }
        rename(menu: mainMenu)
        hideUpdater(in: mainMenu)
    }

    /// Replace "Ghostty" with "Proxica" in every menu and item title,
    /// except items that link to Ghostty's own documentation.
    private static func rename(menu: NSMenu) {
        menu.title = rebrand(menu.title)
        for item in menu.items {
            if item.title.hasSuffix(" Help") && item.title.contains("Ghostty") {
                item.title = "Ghostty Documentation"
            } else {
                item.title = rebrand(item.title)
            }
            if let submenu = item.submenu {
                rename(menu: submenu)
            }
        }
    }

    private static func rebrand(_ title: String) -> String {
        title.replacingOccurrences(of: "Ghostty", with: appName)
    }

    /// Proxica has no update feed until it ships its own (phase 5), so the
    /// upstream "Check for Updates" item is hidden. Automatic checks are
    /// already off via SUEnableAutomaticChecks in Proxica-Info.plist.
    private static func hideUpdater(in menu: NSMenu) {
        let checkForUpdates = NSSelectorFromString("checkForUpdates:")
        for item in menu.items {
            if item.action == checkForUpdates {
                item.isHidden = true
            }
            if let submenu = item.submenu {
                hideUpdater(in: submenu)
            }
        }
    }
}
