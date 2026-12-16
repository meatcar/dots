return {

  { -- associate sessions with cwd
    'rmagatti/auto-session',
    lazy = false,
    keys = {
      { '<leader>vss', '<cmd>AutoSession save<CR>',          desc = 'Save' },
      { '<leader>vsd', '<cmd>AutoSession delete<CR>',        desc = 'Delete' },
      { '<leader>vsA', '<cmd>AutoSession deletePicker<CR>',  desc = 'Pick to delete' },
      { '<leader>vsa', '<cmd>AutoSession search<CR>',        desc = 'Pick to restore' },
      { '<leader>vsp', '<cmd>AutoSession purgeOrphaned<CR>', desc = 'Purge non-existing' },
    },
    init = function()
      require('which-key').add({ '<leader>vs', group = 'session' })
    end,
    config = function()
      vim.o.sessionoptions = "blank,buffers,curdir,folds,help,tabpages,winsize,winpos,terminal,localoptions"
      ---@diagnostic disable-next-line: missing-fields
      require('auto-session').setup {
        git_use_branch_name = true,
        pre_save_cmds = { 'Neotree close', function()
          require('neogit').close()
        end, function()
          -- for barbar.nvim
          vim.api.nvim_exec_autocmds('User', { pattern = 'SessionSavePre' })
        end },
        session_lens = {
          load_on_setup = false,
        }
      }
    end,
  }
}
