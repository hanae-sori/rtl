# RTL Workspace Directory Structure

~~~text
.
├── .gitattributes
├── .gitignore
├── Makefile
├── README.md
├── TREE.md
├── boards
│   ├── README.md
│   ├── avnet
│   │   └── zedboard
│   │       ├── BOARD.md
│   │       ├── bd
│   │       ├── config.tcl
│   │       ├── constraints
│   │       ├── docs
│   │       └── presets
│   ├── digilent
│   │   └── arty-a7-100
│   │       ├── BOARD.md
│   │       ├── bd
│   │       ├── board_files
│   │       ├── config.tcl
│   │       ├── constraints
│   │       ├── docs
│   │       └── presets
│   └── xilinx
│       ├── kv260
│       │   ├── BOARD.md
│       │   ├── bd
│       │   ├── config.tcl
│       │   ├── constraints
│       │   ├── docs
│       │   └── presets
│       ├── vck190
│       │   ├── BOARD.md
│       │   ├── bd
│       │   ├── config.tcl
│       │   ├── constraints
│       │   ├── docs
│       │   └── presets
│       ├── zcu102
│       │   ├── BOARD.md
│       │   ├── bd
│       │   ├── config.tcl
│       │   ├── constraints
│       │   ├── docs
│       │   └── presets
│       └── zcu104
│           ├── BOARD.md
│           ├── bd
│           ├── config.tcl
│           ├── constraints
│           ├── docs
│           └── presets
├── common
│   ├── hooks
│   │   ├── commit-msg
│   │   ├── pre-commit
│   │   └── pre-push
│   ├── make
│   │   ├── common.mk
│   │   ├── ip.mk
│   │   └── project.mk
│   ├── rules
│   │   ├── DESIGN_RULES.md
│   │   ├── IP_RULES.md
│   │   ├── TB_RULES.md
│   │   ├── VIVADO_RULES.md
│   │   └── images
│   │       └── hdl_encryption_xsim.png
│   ├── scripts
│   │   ├── check_env.sh
│   │   ├── check_hdl_tree.sh
│   │   ├── create_env.sh
│   │   ├── create_project.sh
│   │   ├── enc_names.sh
│   │   ├── enc_top.sh
│   │   ├── git_workflow.sh
│   │   ├── hdl_categories.conf
│   │   ├── hdl_categories.sh
│   │   ├── ip_private.sh
│   │   ├── ip_wrapper.sh
│   │   ├── load_env.sh
│   │   ├── local_projects.conf
│   │   ├── make_wrapper.sh
│   │   ├── print_tree.sh
│   │   ├── private_paths.sh
│   │   ├── private_root.sh
│   │   ├── project_info.sh
│   │   ├── rtl_header.sh
│   │   ├── run_encrypt.sh
│   │   ├── run_lint.sh
│   │   ├── run_package.sh
│   │   ├── run_sim.sh
│   │   ├── run_verilator.sh
│   │   ├── run_vivado.sh
│   │   ├── run_xsct.sh
│   │   ├── test_check_hdl_tree.sh
│   │   ├── test_create_project.sh
│   │   ├── test_enc_top.sh
│   │   ├── test_encrypt.sh
│   │   ├── test_git_workflow.sh
│   │   ├── test_ip_private.sh
│   │   ├── test_lint.sh
│   │   ├── test_package.sh
│   │   ├── test_preflight.sh
│   │   ├── test_private_root.sh
│   │   ├── test_project_flow.sh
│   │   ├── test_rtl_header.sh
│   │   ├── test_sim.sh
│   │   ├── upload_imports.conf
│   │   ├── upload_list.sh
│   │   └── upload_releases.conf
│   ├── tcl
│   │   ├── build_project.tcl
│   │   ├── create_project.tcl
│   │   ├── create_vitis.tcl
│   │   ├── encrypt_hdl.tcl
│   │   ├── hdl_top_info.tcl
│   │   ├── package_ip.tcl
│   │   ├── rtl_common.tcl
│   │   └── run_app.tcl
│   └── templates
│       ├── env.sh.example
│       ├── ip_project
│       │   ├── .gitignore
│       │   ├── Makefile
│       │   ├── README.md
│       │   ├── docs
│       │   ├── package
│       │   ├── reports
│       │   ├── src
│       │   └── vivado
│       ├── ip_project_common
│       │   ├── Makefile
│       │   └── README.md
│       └── project
│           ├── .gitignore
│           ├── Makefile
│           ├── README.md
│           ├── docs
│           ├── reports
│           ├── src
│           └── vivado
├── ip
│   └── hanaesori
├── ip_projects
├── projects
│   └── EVAL_AD7606BFMCZ
│       ├── .gitignore
│       ├── Makefile
│       ├── README.md
│       ├── TREE.md
│       ├── docs
│       │   ├── ARCHITECTURE.md
│       │   ├── CHANGELOG.md
│       │   ├── COMPATIBILITY.md
│       │   ├── REGISTER_MAP.md
│       │   ├── SPEC.md
│       │   └── TEST_PLAN.md
│       ├── reports
│       │   ├── STA
│       │   ├── lint
│       │   ├── resource
│       │   └── sim
│       ├── src
│       │   ├── app
│       │   ├── constraints
│       │   ├── hdl
│       │   └── tb
│       └── vivado
│           ├── compat
│           └── config.tcl
└── src
    ├── app
    │   └── EVAL_AD7606BFMCZ
    ├── fw
    ├── hdl
    │   ├── ai
    │   └── import
    └── tb
        └── common

82 directories, 99 files
~~~
