return {
  {
    'rcarriga/nvim-notify',
    keys = {
      {
        '<leader>vnd',
        function()
          require('notify').dismiss { silent = true, pending = true }
        end,
        desc = 'Dismiss',
      },
      { '<leader>vnn', '<cmd>Telescope notify<CR>', desc = 'History' },
      { '<leader>on',  '<cmd>Telescope notify<CR>', desc = 'Notifications' }
    },
    init = function()
      require('which-key').add({ '<leader>vn', group = 'notifications' })
      vim.notify = vim.schedule_wrap(function(...) return require('notify')(...) end)
    end,
    opts = {
      background_colour = '#000000',
      render = 'compact',
    },
    config = function(_, opts)
      local notify = require 'notify'
      notify.setup(opts)
    end,
  },

}
