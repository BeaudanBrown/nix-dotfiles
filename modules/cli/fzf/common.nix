{ pkgs, ... }:
{
  hm.primary.programs.fzf = {
    enable = true;
    enableZshIntegration = true;

    # Atuin owns Ctrl-R (synced history); fzf keeps Ctrl-T and Alt-C.
    historyWidget.command = "";

    # Use fd for file and directory search (respects .gitignore by default)
    defaultCommand = "${pkgs.fd}/bin/fd --type f --hidden --follow --exclude .git";
    fileWidget.command = "${pkgs.fd}/bin/fd --type f --hidden --follow --exclude .git";
    changeDirWidget.command = "${pkgs.fd}/bin/fd --type d --hidden --follow --exclude .git";

    # Default options for all fzf invocations
    defaultOptions = [
      "--height=40%"
      "--layout=reverse"
      "--border=none"
    ];

    # Options for Ctrl+T (file widget)
    fileWidget.options = [
      "--prompt=GIT> "
      "--header=CTRL-G: toggle gitignore"
      "--bind=ctrl-g:reload(${pkgs.fd}/bin/fd --type f --hidden --follow --exclude .git --no-ignore)+change-prompt(ALL> )+change-header(CTRL-G: toggle gitignore)"
    ];

    # Options for Alt+C (change directory widget)
    changeDirWidget.options = [
      "--prompt=GIT> "
      "--header=CTRL-G: toggle gitignore"
      "--bind=ctrl-g:reload(${pkgs.fd}/bin/fd --type d --hidden --follow --exclude .git --no-ignore)+change-prompt(ALL> )+change-header(CTRL-G: toggle gitignore)"
    ];
  };
}
