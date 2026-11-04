set project_dir [file normalize [file dirname [info script]]]
set repo_dir [file dirname $project_dir]
set python [expr {$tcl_platform(platform) eq "windows" ? "python" : "python3"}]
if {[info exists env(PYTHON)] && $env(PYTHON) ne ""} {
    set python $env(PYTHON)
}
if {[catch {exec $python [file join $repo_dir scripts check_gowin_ip.py] 2>@1} check_result]} {
    error "Gowin ADC preflight failed:\n$check_result\nSee docs/GOWIN_IP.md. Set PYTHON to your Python executable if needed."
}
puts $check_result
open_project [file join $project_dir c_u1_full c_u1_full.gprj]
run all
run close
