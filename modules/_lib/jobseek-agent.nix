# The two agentic-jobseek launchd agents (jobseek-weekly, jobseek-career-sites) share these
# facts: where the checkout lives, and the PATH tail an agent needs, because launchd hands
# it a bare PATH. Each unit prepends only its own interpreters (fleet audit d2-30, d7-18).
# The `slug =` binding stays in each unit file: heartbeat-workflow-parity reads it there.
{ home, profileDirectory }:
{
  checkout = "${home}/Developer/github.com/ismailkattakath/agentic-jobseek";
  pathTail = [
    "${profileDirectory}/bin"
    "/run/current-system/sw/bin"
    "/nix/var/nix/profiles/default/bin"
    "/usr/bin"
    "/bin"
    "/usr/sbin"
    "/sbin"
  ];
}
