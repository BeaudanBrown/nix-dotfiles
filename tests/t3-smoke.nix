# Disposable, account-free VM: no fleet secrets, NAS, GPU, local LLM or
# Anthropic access. Boots the pinned T3 + Pi under the restricted unit.
let
  inputs = import ./dsh-inputs.nix;
  pkgs = import inputs.nixpkgs { system = "x86_64-linux"; };
  state = "/var/lib/dsh-agent";
in
pkgs.testers.runNixOSTest {
  name = "t3-agent-service";
  nodes.machine =
    { lib, ... }:
    {
      imports = [
        ../modules/services/dsh/main.nix
        ../modules/services/t3/main.nix
      ];
      _module.args.inputs = inputs;
      # T3 reuses DSH's identity, NFS guard and slice; DSH itself need not run.
      services.dshTrial.enable = true;
      systemd.services.dsh-agent.wantedBy = lib.mkForce [ ];
      services.t3Trial.enable = true;
      services.resolved.enable = true;
      users.groups.dsh-agent = { };
      users.groups.agent-workspace = { };
      users.users.dsh-agent = {
        isSystemUser = true;
        group = "dsh-agent";
      };
      systemd.tmpfiles.rules = [
        "d /agent 2770 dsh-agent agent-workspace - -"
        "d /var/lib/agent-mocks 0700 dsh-agent dsh-agent - -"
      ];
      # Checks run as the service user, inside the same root and mounts.
      systemd.services.t3-agent.serviceConfig.ExecReload = pkgs.writeShellScript "check-t3-unit" ''
        set -eu
        test "$(pwd)" = "$HOME"
        test "$XDG_RUNTIME_DIR" = /run/t3-agent
        test "$(stat -c %a "$XDG_RUNTIME_DIR")" = 700
        test ! -x /home
        test ! -x /root
        test ! -e /run/secrets
        test -s /etc/t3code/policy.json
        test ! -w /etc/t3code/policy.json
        # Nix owns Pi's config files; the agent dir itself stays writable.
        for f in models.json settings.json AGENTS.md; do
          test -s "$PI_CODING_AGENT_DIR/$f"
          test ! -w "$PI_CODING_AGENT_DIR/$f"
        done
        test -w "$PI_CODING_AGENT_DIR"
        test -d ${state}/claude-code
        test "$(stat -c '%U:%G:%a' ${state}/claude-code)" = dsh-agent:dsh-agent:700
        test "$CLAUDE_CONFIG_DIR" = ${state}/claude-code
        test "$PI_CLAUDE_CODE_CONFIG_DIR" = "$CLAUDE_CONFIG_DIR"
        test -r ${inputs.pi-claude-code}/src/index.ts
        grep -Fq '"defaultProvider":"claude-code"' "$PI_CODING_AGENT_DIR/settings.json"
        grep -Fq '${inputs.pi-claude-code}/src/index.ts' "$PI_CODING_AGENT_DIR/settings.json"
        for skill in grilling domain-modeling; do
          test -r "$PI_CODING_AGENT_DIR/skills/$skill/SKILL.md"
        done
        pi --version
        command -v claude git rg fd secretspec >/dev/null
        # Chromium's sandbox needs unprivileged user namespaces here.
        unshare --user --map-root-user true
        grep -Eq '^nameserver[[:space:]]+127\.0\.0\.53$' /etc/resolv.conf
      '';
      environment.systemPackages = [ pkgs.curl ];
      virtualisation.memorySize = 4096;
      virtualisation.cores = 2;
    };
  testScript = ''
    service = "t3-agent.service"

    def main_pid():
        return int(machine.succeed(f"systemctl show --property=MainPID --value {service}"))

    def check_main_mounts(phase):
        pid = main_pid()
        assert pid > 0, f"{phase}: {service} has no main PID"
        mountinfo = machine.succeed(f"awk '{{ print $5, $6 }}' /proc/{pid}/mountinfo")
        mounts = dict(line.split() for line in mountinfo.splitlines() if line.strip())
        for path in (
            "/etc/passwd",
            "/etc/gitconfig",
            "/etc/ssl/certs/ca-certificates.crt",
            "/etc/t3code/policy.json",
            "${state}/pi/models.json",
            "${state}/pi/settings.json",
            "${state}/pi/AGENTS.md",
        ):
            assert "ro" in mounts.get(path, "").split(","), f"{phase}: no read-only mount at {path}"
            machine.succeed(f"test -s /proc/{pid}/root{path}")
        assert "rw" in mounts.get("/run/t3-agent", "").split(","), f"{phase}: runtime dir not writable"
        root = machine.succeed(f"systemctl show --property=RootDirectory --value {service}").strip()
        assert root.startswith("/run/t3-agent-roots/"), f"{phase}: unexpected RootDirectory {root!r}"
        cgroup = machine.succeed(f"cat /proc/{pid}/cgroup")
        assert "/agents.slice/" in cgroup, f"{phase}: not in the shared agents slice: {cgroup!r}"
        return pid

    machine.start()
    machine.wait_for_unit(service)
    # An invalid managed policy makes T3 exit before it listens.
    machine.wait_for_open_port(3773, timeout=300)
    boot_pid = check_main_mounts("boot")
    machine.succeed("curl -sf http://127.0.0.1:3773/.well-known/t3/environment | grep -q serverVersion")
    machine.succeed("curl -sf http://127.0.0.1:3773/ | grep -qi '<html'")
    machine.succeed(f"systemctl reload {service}")
    machine.fail("grep -q 'cannot use the managed policy' ${state}/t3-service.log")

    # Operator pairing path: one-time link for the public hostname, from outside the unit.
    out = machine.succeed("t3-grill-pair smoke-test")
    assert "https://t3.bepis.lol/pair#token=" in out, "pairing helper printed no link"
    machine.succeed("test \"$(stat -c %U ${state}/t3/userdata)\" = dsh-agent")

    machine.succeed(f"systemctl restart {service}")
    machine.wait_for_unit(service)
    machine.wait_for_open_port(3773, timeout=300)
    restart_pid = check_main_mounts("restart")
    assert restart_pid != boot_pid, f"{service} kept MainPID {boot_pid} after restart"
  '';
}
