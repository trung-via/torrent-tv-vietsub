# Historical G1 0.20.6 builder retired from current source (OMP 0.30.4 migration).
# The old manual workflow pins 9a3d22967209761396c93d03df5ce71d4be06324,
# where the original builder remains unchanged for historical reproduction.
# Current product builds use hostops/jobs/omp-u5-p4-cursor.ps1 with the
# existing authorized, exact-SHA HostOps route; no implicit dispatch here.
[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$AppRepoRoot,
      [Parameter(Mandatory=$true)][string]$SourceCommit)
throw 'G1 legacy builder retired on current source; use the existing OMP 0.30.4 U5 build route.'
