import Testing
@testable import Ghostty

struct SidebarLaunchTests {
    @Test func readsShellPathsAndQuotesThem() {
        #expect(SidebarShells.parse("# shells\n\n/bin/bash\n  /bin/zsh  \nrelative\n") == ["/bin/bash", "/bin/zsh"])
        #expect(SidebarShells.loginCommand("/a b/it's") == "exec '/a b/it'\\''s' -l")
    }
}
