-- Build with cargo, then pick one of the produced executables.
-- Runs inside nvim-dap's coroutine, so the build doesn't block the UI.
---@param args string[] cargo subcommand and flags, e.g. { "build" } or { "test", "--no-run" }
---@param want fun(artifact: table): boolean
local function cargo_executable(args, want)
  return coroutine.create(function(dap_co)
    local function done(path)
      coroutine.resume(dap_co, path or require("dap").ABORT)
    end
    local cmd = vim.list_extend({ "cargo" }, args)
    table.insert(cmd, "--message-format=json")
    vim.notify("Running " .. table.concat(cmd, " ") .. " ...")
    vim.system(cmd, { text = true }, function(res)
      vim.schedule(function()
        local exes = {}
        for line in vim.gsplit(res.stdout or "", "\n", { trimempty = true }) do
          local ok, msg = pcall(vim.json.decode, line)
          if ok and msg.reason == "compiler-artifact" and type(msg.executable) == "string" and want(msg) then
            table.insert(exes, msg.executable)
          end
        end
        if res.code ~= 0 or #exes == 0 then
          vim.notify("cargo " .. args[1] .. " failed or produced no executables", vim.log.levels.ERROR)
          return done()
        end
        if #exes == 1 then
          return done(exes[1])
        end
        vim.ui.select(exes, {
          prompt = "Executable",
          format_item = function(p)
            return vim.fn.fnamemodify(p, ":.")
          end,
        }, done)
      end)
    end)
  end)
end

return {
  {
    "mfussenegger/nvim-dap",
    dependencies = {
      { "rcarriga/nvim-dap-ui", dependencies = { "nvim-neotest/nvim-nio" }, opts = {} },
      "leoluz/nvim-dap-go",
      "mfussenegger/nvim-dap-python",
    },
    keys = {
      { "<F5>", function() require("dap").continue() end, desc = "Debug: continue / start" },
      { "<F10>", function() require("dap").step_over() end, desc = "Debug: step over" },
      { "<F11>", function() require("dap").step_into() end, desc = "Debug: step into" },
      { "<F12>", function() require("dap").step_out() end, desc = "Debug: step out" },
      { "<leader>db", function() require("dap").toggle_breakpoint() end, desc = "Toggle breakpoint" },
      {
        "<leader>dB",
        function() require("dap").set_breakpoint(vim.fn.input("Condition: ")) end,
        desc = "Conditional breakpoint",
      },
      { "<leader>dc", function() require("dap").continue() end, desc = "Continue / start" },
      { "<leader>dC", function() require("dap").run_to_cursor() end, desc = "Run to cursor" },
      { "<leader>dl", function() require("dap").run_last() end, desc = "Run last" },
      { "<leader>dt", function() require("dap").terminate() end, desc = "Terminate" },
      { "<leader>dr", function() require("dap").repl.toggle() end, desc = "Toggle REPL" },
      { "<leader>du", function() require("dapui").toggle() end, desc = "Toggle debug UI" },
      { "<leader>de", function() require("dapui").eval() end, mode = { "n", "v" }, desc = "Eval expression" },
      {
        "<leader>dT",
        function()
          local ft = vim.bo.filetype
          if ft == "go" then
            require("dap-go").debug_test()
          elseif ft == "python" then
            require("dap-python").test_method()
          else
            vim.notify("No debug-test-under-cursor for " .. ft .. " (use <F5>)", vim.log.levels.WARN)
          end
        end,
        desc = "Debug test under cursor (Go, Python)",
      },
    },
    config = function()
      local dap, dapui = require("dap"), require("dapui")

      dap.listeners.after.event_initialized.dapui = dapui.open
      dap.listeners.before.event_terminated.dapui = dapui.close
      dap.listeners.before.event_exited.dapui = dapui.close

      vim.fn.sign_define("DapBreakpoint", { text = "●", texthl = "DiagnosticError" })
      vim.fn.sign_define("DapBreakpointCondition", { text = "◆", texthl = "DiagnosticWarn" })
      vim.fn.sign_define("DapStopped", { text = "▶", texthl = "DiagnosticOk", linehl = "Visual" })

      local mason = vim.fn.stdpath("data") .. "/mason"

      -- Go: delve. Adds "Debug", "Debug test", "Attach", and more to <F5>.
      require("dap-go").setup({ delve = { path = mason .. "/bin/dlv" } })

      -- Python: debugpy from Mason. Runs your code with the project's interpreter
      -- (an active virtualenv, or .venv / venv in the project), not debugpy's own.
      require("dap-python").setup(mason .. "/packages/debugpy/venv/bin/python")
      require("dap-python").test_runner = "pytest"

      dap.adapters.codelldb = {
        type = "server",
        port = "${port}",
        executable = {
          command = mason .. "/bin/codelldb",
          args = { "--port", "${port}" },
        },
      }

      local base = {
        type = "codelldb",
        request = "launch",
        cwd = "${workspaceFolder}",
        stopOnEntry = false,
      }
      local rust = vim.tbl_extend("force", base, { sourceLanguages = { "rust" } }) -- pretty-printers for String, Vec, ...
      dap.configurations.rust = {
        vim.tbl_extend("force", rust, {
          name = "Debug binary (cargo build)",
          program = function()
            return cargo_executable({ "build" }, function(a)
              return vim.tbl_contains(a.target.kind, "bin")
            end)
          end,
        }),
        vim.tbl_extend("force", rust, {
          name = "Debug tests (cargo test --no-run)",
          program = function()
            return cargo_executable({ "test", "--no-run" }, function(a)
              return a.profile.test
            end)
          end,
        }),
        vim.tbl_extend("force", rust, {
          name = "Debug binary with args (cargo build)",
          program = function()
            return cargo_executable({ "build" }, function(a)
              return vim.tbl_contains(a.target.kind, "bin")
            end)
          end,
          args = function()
            return vim.split(vim.fn.input("Args: "), " ", { trimempty = true })
          end,
        }),
      }

      -- C / C++: build it yourself (with -g), then pick the executable.
      local function pick_exe()
        return require("dap.utils").pick_file({
          filter = function(f)
            return not f:find("/%.git/") and not f:find("/node_modules/")
          end,
        })
      end
      local c = {
        vim.tbl_extend("force", base, { name = "Launch executable", program = pick_exe }),
        vim.tbl_extend("force", base, {
          name = "Launch executable with args",
          program = pick_exe,
          args = function()
            return vim.split(vim.fn.input("Args: "), " ", { trimempty = true })
          end,
        }),
        { name = "Attach to process", type = "codelldb", request = "attach", pid = require("dap.utils").pick_process },
      }
      dap.configurations.c = c
      dap.configurations.cpp = c
    end,
  },
}
