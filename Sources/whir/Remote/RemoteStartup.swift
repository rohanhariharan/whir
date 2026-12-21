import Foundation

/// The same startup files a shell gets here, taken along to another computer, so
/// that commands over there are marked with how they ended too.
///
/// They go inside the command ssh runs, written to `~/.whir/startup` over there
/// each time, so nothing has to be installed first. The script they go into is
/// in single quotes, so they travel as base64, which has none.
enum RemoteStartup {
    /// Where they are kept over there.
    static let folder = "$HOME/.whir/startup"

    /// Lines for `sh` that write the files, and leave `$whir_start` naming the
    /// way to start a shell with them, or empty if they couldn't be written.
    static var lines: String {
        let files = [("shell", "zsh", "zsh/.zshenv"), ("shell", "bash", "bash/whir.bash"), ("shell", "fish", "fish/whir.fish")]
            .compactMap { resource, type, place in
                Bundle.module.url(forResource: resource, withExtension: type)
                    .flatMap { try? Data(contentsOf: $0) }
                    .map { (place, $0) }
            } + [("start", Data(launcher.utf8))]
        return """
        whir_start=
        if printf QQ== | base64 -d >/dev/null 2>&1; then whir_b64=-d; else whir_b64=-D; fi
        if (umask 077; mkdir -p "\(folder)/zsh" "\(folder)/bash" "\(folder)/fish") 2>/dev/null &&
        \(files.map { place, data in
            #"printf "%s" \#(data.base64EncodedString()) | base64 $whir_b64 > "\#(folder)/\#(place).$$" 2>/dev/null && mv -f "\#(folder)/\#(place).$$" "\#(folder)/\#(place)" &&"#
        }.joined(separator: "\n"))
        true; then whir_start="sh \(folder)/start"; fi

        """
    }

    /// Starts your shell over there the way one starts here. A shell Whir has
    /// no file for starts as it would have anyway.
    private static let launcher = """
    #!/bin/sh
    # Whir starts your shell with this, to mark each command with how it ended.
    # It is written again each time Whir connects; removing it changes nothing.
    here=$(dirname "$0")
    case "${SHELL##*/}" in
    zsh)
      if [ -r "$here/zsh/.zshenv" ]; then
        if [ "${ZDOTDIR+set}" = set ]; then WHIR_ZDOTDIR=$ZDOTDIR; export WHIR_ZDOTDIR; fi
        ZDOTDIR=$here/zsh; export ZDOTDIR
      fi
      exec "$SHELL" -l ;;
    bash) [ -r "$here/bash/whir.bash" ] && exec "$SHELL" --rcfile "$here/bash/whir.bash" -i ;;
    fish) [ -r "$here/fish/whir.fish" ] && exec "$SHELL" -l -C "source '$here/fish/whir.fish'" ;;
    esac
    exec "$SHELL" -l

    """
}
