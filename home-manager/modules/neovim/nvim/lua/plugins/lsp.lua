local keymaps = require 'core/keymaps'

local signs = { Error = '󰅚', Warn = '', Hint = '󰌶', Info = '󰋽' }
local sign_text, sign_numhl = {}, {}
for type, icon in pairs(signs) do
  local severity = vim.diagnostic.severity[type:upper()]
  sign_text[severity] = icon
  sign_numhl[severity] = 'DiagnosticSign' .. type
end
vim.diagnostic.config {
  signs = { text = sign_text, numhl = sign_numhl },
  virtual_lines = false,
  virtual_text = true,
  update_in_insert = true,
}

return {
  {
    'neovim/nvim-lspconfig',
    version = "*",
    event = me.o.events.buf_early,
    dependencies = {
      { "b0o/schemastore.nvim" },
      { "folke/neoconf.nvim", opts = {}, cmd = 'Neoconf' },
      { "folke/lazydev.nvim", opts = {} },
    },
    keys = {
      { '<leader>llr', '<Cmd>LspRestart<CR>', desc = 'Restart' },
      { '<leader>llo', '<Cmd>LspStop<CR>',    desc = 'Stop' },
      { '<leader>lla', '<Cmd>LspStart<CR>',   desc = 'Start' },
      { '<leader>lll', '<Cmd>LspInfo<CR>',    desc = 'Info' },
    },
    init = function()
      require('which-key').add({ '<leader>ll', group = 'lspconfig' })
    end,
    config = function()
      require 'lazydev'
      local servers = {
        -- NES + inline completions, see plugins/ai.lua
        copilot = {
          root_dir = function(bufnr, on_dir)
            local name = vim.fs.basename(vim.api.nvim_buf_get_name(bufnr))
            if name == '.env' or name:match('^%.env%.') then return end
            on_dir(vim.fs.root(bufnr, '.git'))
          end,
        },
        lua_ls = {
          settings = {
            Lua = {
              runtime = { version = 'LuaJIT' },
              workspace = {
                checkThirdParty = false,
              },
              telemetry = { enable = false },
            },
          },
        },
        nil_ls = {
          formatting = {
            command = 'nixfmt',
          }
        },
        terraformls = {},
        gopls = {},
        ansiblels = {},
        elixirls = {
          cmd = { "language_server.sh" },
        },
        eslint = {},
        cssls = {
          handlers = {
            ["textDocument/diagnostic"] = function() end
          }
        },
        html = {},
        bashls = {},
        dockerls = {},
        zls = {},
        ts_ls = {
          root_markers = { "package.json" },
          workspace_required = true,
        },
        denols = {
          root_markers = { "deno.json", "deno.jsonc" },
          workspace_required = true,
        },
        jsonls = {
          settings = {
            json = {
              schemas = require('schemastore').json.schemas(),
              validate = { enable = true },
            },
          },
          handlers = {
            ["textDocument/diagnostic"] = function() end
          }
        },
        yamlls = {
          settings = {
            yaml = {
              schemas = require('schemastore').yaml.schemas(),
              schemaStore = { enable = false, url = "" },
            },
          },
        }
      }

      local capabilities = require('blink.cmp').get_lsp_capabilities({}, false)
      local on_attach = keymaps.lsp_on_attach

      vim.lsp.config('*', {
        capabilities = capabilities,
        on_attach = on_attach,
      })

      -- TODO: remove when nvim includes fix: async root_dir start errors on wiped buffer
      -- see https://github.com/neovim/neovim/pull/42488
      local lsp_start = vim.lsp.start
      ---@diagnostic disable-next-line: duplicate-set-field
      vim.lsp.start = function(config, opts)
        if opts and opts.bufnr and not vim.api.nvim_buf_is_valid(opts.bufnr) then return end
        return lsp_start(config, opts)
      end

      for server, config in pairs(servers) do
        vim.lsp.config(server, config)
        vim.lsp.enable(server)
      end
    end,
  },

  {
    -- peek definitions/type-definitions in a floating window (replaces lspsaga peek)
    'rmagatti/goto-preview',
    event = me.o.events.buf_early,
    opts = {},
  },

  {
    -- symbol outline sidebar (replaces lspsaga outline)
    'hedyhli/outline.nvim',
    cmd = 'Outline',
    keys = {
      { '<leader>lo', '<Cmd>Outline<CR>', desc = 'Outline' },
    },
    opts = {},
  },

  {
    -- show all LSP errors
    'folke/trouble.nvim',
    cmd = 'Trouble',
    keys = {
      { '<leader>ol', '<Cmd>Trouble diagnostics toggle<CR>',    desc = 'LSP List' },
      { '<leader>lr', '<Cmd>Trouble lsp_references toggle<CR>', desc = 'References' },
    },
    opts = {},
  },

  {
    'cshuaimin/ssr.nvim',
    keys = {
      {
        '<leader>sR',
        function()
          require('ssr').open()
        end,
        desc = 'Structural Search/Replace',
        mode = { 'n', 'x' },
      },
    },
    opts = {
      min_width = 50,
      min_height = 5,
      keymaps = {
        close = 'q',
        next_match = 'n',
        prev_match = 'N',
        replace_all = '<leader><cr>',
      },
    },
  },

  {
    'j-hui/fidget.nvim',
    event = me.o.events.verylazy,
    opts = {
      progress = { display = { progress_icon = { pattern = 'dots' } } },
      notification = { window = { winblend = 0 } },
    },
  },

  {
    'ray-x/lsp_signature.nvim',
    event = me.o.events.buf_early,
    opts = {}
  },

  -- { -- defer diagnostics until insert mode is exited
  --   'yorickpeterse/nvim-dd',
  --   event = me.o.events.buf_early,
  --   opts = {}
  -- }
}
