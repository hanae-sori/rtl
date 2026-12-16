# Testbench Rules

Applies to the testbenches of IP projects. Design rules:
`DESIGN_RULES.md`. More rules (structure, naming, checkers) are
planned.

## Places

- The testbench of an IP stays in its project, under `src/tb/`;
  helpers shared by several IPs are in the workspace
  `src/tb/common/` (`DESIGN_RULES.md`, Source Tree and Shared RTL
  Sources).
- The project Makefile names the testbench: `SIM_TOP` and
  `SIM_FILES` for a Verilog/SystemVerilog testbench,
  `SIM_CPP_FILES` for a C++ testbench that drives the design top
  `HDL_TOP` (`README.md`, IP Simulation).
- In the shared project of a category
  (`ip_projects/<kind>/<category>/common/`) each module has its
  own testbench in `src/tb/<module>/` (or uses
  `src/tb/common/`), named by `SIM_TOP_<module>`,
  `SIM_FILES_<module>`, and `SIM_CPP_FILES_<module>`;
  `make sim HDL_TOP=<module>` runs it.
- Design files never include `sim.svh`; the simulation flow
  compiles it first where it exists.

## Result Line

`make sim` decides the result of a run from its output:

- A testbench prints one line that starts with
  `SIM_RESULT: PASS` when every check passed, and a line that
  starts with `SIM_RESULT: FAIL` (a reason may follow) for a
  failed check.
- The run passes only when it ends with exit code 0, a PASS line
  is present, and no FAIL line is present. A run without a result
  line fails, so a testbench that stops early does not pass.
- Print the PASS line last, after every check, and end the run
  with `$finish` (C++: return 0 from `main`).
- `$fatal`, `$stop`, `$error`, and a failed assertion without an
  action block (its default is `$error`) fail a run: Verilator
  ends with an error code at the first of them. The Vivado
  simulator ends with exit code 0 after `$fatal` and `$stop` and
  goes on after `$error` and a failed assertion (measured with
  2023.1), so `make sim` fails its run for a line that starts
  with `Fatal: `, `$stop called`, `Error: `, or
  `ERROR: Assertion failed` (a concurrent assertion). A testbench
  prints no line of its own that starts with these words.
- An action block replaces that default: after
  `assert (x) else $display(...);` or `else $warning(...);` no
  tool fails the run (measured). An action block calls `$error`
  or `$fatal(1, "...")`, or counts the failure into the FAIL
  line.
- No deferred assertions (`assert #0`, `assert final`): the
  Vivado simulator 2023.1 ignores `assert #0` with a warning when
  it compiles (measured; `assert final` NOT TESTED), so a failure
  is not seen there.
- Give `$fatal` the finish number 1 and a message
  (`$fatal(1, "...")`): after `$fatal(0);` the Vivado simulator
  2023.1 prints nothing and goes on (measured), so `make sim`
  cannot see it there.
- A run has no time limit. A testbench with a free-running clock
  ends itself, also when the design never answers:

  ```systemverilog
  initial begin
      #(TIMEOUT_NS);
      $display("SIM_RESULT: FAIL timeout");
      $finish;
  end
  ```

The end of a testbench:

```systemverilog
if (errors == 0) $display("SIM_RESULT: PASS");
else             $display("SIM_RESULT: FAIL %0d errors", errors);
$finish;
```

## Run Directory

A simulation runs in its build directory
`obj_dir/sim_<way>/` of the project (not tracked). A file opened
by a relative name is read and written there, so a testbench
writes nothing into the project by accident. Passing the place of
an input data file (for example for `$readmemh`) to a run is NOT
IMPLEMENTED: a define of `SIM_DEFINES` cannot hold a path. Keep
such data in the testbench source until it is.

## Ways

A testbench in Verilog/SystemVerilog runs with Verilator
(`--binary --timing`) and with the Vivado simulator; keep it
inside what both accept. A C++ testbench runs with Verilator
only. The way `xsim-enc` runs the same Verilog/SystemVerilog
testbench with the Vivado simulator against the encrypted
files of the IP (`ENC_IPS`; `README.md`, IP Simulation); there
is no Verilator way for encrypted files.

Wrap a statement that starts with an event control
(`@(...);` or `@(...) <statement>`) in `begin ... end`
wherever it is the statement of an `if` or `else` branch or
of a `case` item (for example
`if (p) begin @(posedge clk); end`). Inside a task the Vivado
simulator 2023.1 as `make sim` runs it (xelab without
`-debug`) does not wait on such a bare branch statement,
`@(posedge clk);` or `@(posedge clk) x = ...;` when nothing
reads `x`, and prints no warning or error; directly in an
`initial` block the same bare forms waited (measured).
Verilator 5.053 waits in every form, so a testbench with the
bare form in a task behaves differently in the two ways.

In `xsim-enc` the IP's own plain files and its own `include/`
are not compiled; shared code of a `common` place,
`src/tb/common/`, and the project's `src/tb` stay plain, and
so does the top wrapper that `make ip` generates for a
private IP when `HDL_FILES` names it (a testbench that
instantiates the wrapper needs that). Keep the macros and
headers of a testbench in the project's `src/tb/` or in
`src/tb/common/`: a header of the IP's own `include/` that the
testbench includes comes from the encrypted files in that way
(NOT TESTED). The simulator shows no scope or signal inside an
encrypted module or entity; a testbench reads one only through
a hierarchical reference by name. A testbench that passes in
`xsim-sv` and fails in `xsim-enc`, or the reverse, shows a
difference between the plain and the encrypted files (or
encrypted files that are older than the plain ones: run
`make encryption` again), or a build that fails on the order
of the encrypted files: `xsim-enc` compiles them in the order
of `HDL_FILES` only where it can tell it, else in number order
(VHDL results always), and a package, or a VHDL entity that
`entity work.<name>` instantiates, must come before the files
that use it (`README.md`, IP Simulation).
