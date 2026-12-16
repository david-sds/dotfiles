local U = require("utils")

-- ============================================================================
-- TITLE: keymaps
-- ABOUT: sets some quality-of-life keymaps
-- ============================================================================

-- Better window navigation - Better window navigation
vim.keymap.set("n", "<C-h>", "<C-w>h", { desc = "Move to left window" })
vim.keymap.set("n", "<C-j>", "<C-w>j", { desc = "Move to bottom window" })
vim.keymap.set("n", "<C-k>", "<C-w>k", { desc = "Move to top window" })
vim.keymap.set("n", "<C-l>", "<C-w>l", { desc = "Move to right window" })

-- Splitting & Resizing
vim.keymap.set("n", "<leader>ss", "<CMD>split<CR>", { desc = "Split window horizontally" })
vim.keymap.set("n", "<leader>sv", "<CMD>vsplit<CR>", { desc = "Split window vertically" })
vim.keymap.set("n", "<C-Up>", "<CMD>resize +2<CR>", { desc = "Increase window height" })
vim.keymap.set("n", "<C-Down>", "<CMD>resize -2<CR>", { desc = "Decrease window height" })
vim.keymap.set("n", "<C-Left>", "<CMD>vertical resize -2<CR>", { desc = "Decrease window width" })
vim.keymap.set("n", "<C-Right>", "<CMD>vertical resize +2<CR>", { desc = "Increase window width" })

-- Better indenting in visual mode
vim.keymap.set("v", "<", "<gv", { desc = "Indent left and reselect" })
vim.keymap.set("v", ">", ">gv", { desc = "Indent right and reselect" })

-- Better J behavior
vim.keymap.set("n", "J", "mzJ`z", { desc = "Join lines and keep cursor position" })

-- Tab managements
vim.keymap.set("n", "<leader>T", "<CMD>tabnew<CR>")
vim.keymap.set("n", "<leader>W", "<CMD>tabclose<CR>")
vim.keymap.set("n", "<leader>O", "<CMD>tabonly<CR>")

-- Toggle Inlay hints
vim.keymap.set("n", "<leader>ti", function()
	local enabled = vim.lsp.inlay_hint.is_enabled()
	vim.lsp.inlay_hint.enable(not enabled)
end, { desc = "Toggle Inlay Hints" })

-- Toggle Undotree
vim.cmd("packadd nvim.undotree")
vim.keymap.set("n", "<leader>tu", function()
	require("undotree").open({
		command = math.floor(vim.api.nvim_win_get_width(0) / 3) .. "vnew",
	})
end, { desc = "Toggle Undotree" })

-- Vim Pack
vim.keymap.set("n", "<leader>U", vim.pack.update, { desc = "Update vim.pack plugins" })
vim.keymap.set("n", "<leader>P", function()
	vim.pack.update(nil, { offline = true })
end, { desc = "Manage vim.pack plugins" })

-- Copy cursor position
vim.keymap.set("n", "<leader>yy", function()
	U.vim.copy_buffer_line(U.vim.position_scope.CWD)
end, { desc = "Copy cursor position" })

vim.keymap.set("n", "<leader>yh", function()
	U.vim.copy_buffer_line(U.vim.position_scope.HOME)
end, { desc = "Copy cursor position" })

vim.keymap.set("n", "<leader>yr", function()
	U.vim.copy_buffer_line(U.vim.position_scope.ROOT)
end, { desc = "Copy cursor position" })

-- Multicursors
local ns = vim.api.nvim_create_namespace("nvim.multicursor")
local function add_cursor(at, next_pattern)
	local pos = vim.fn.getpos(at)
	vim.api.nvim_buf_set_extmark(0, ns, pos[2] - 1, pos[3] - 1, {})
	vim.bo.follow = true -- motions move every cursor
	vim.fn.search(next_pattern) -- unlike `n`, not replayed at every cursor
end
vim.keymap.set("x", "<M-q>", function()
  local text = table.concat(vim.fn.getregion(vim.fn.getpos("v"), vim.fn.getpos(".")), "\n")
	vim.fn.setreg("/", [[\C\V]] .. vim.fn.escape(text, [[\]]):gsub("\n", [[\n]]))
	vim.cmd("normal! \27")
	add_cursor("'<", vim.fn.getreg("/"))
	vim.api.nvim_feedkeys("gn", "n", false)
end, { desc = "Add cursor and select next occurrence" })
vim.keymap.set("n", "<M-q>", function()
	local line, col = vim.api.nvim_get_current_line(), vim.fn.col(".")
	local before = vim.fn.matchstr(line:sub(1, col - 1), [[\k*$]])
	local after = vim.fn.matchstr(line:sub(col), [[^\k\+\|^\S]]) -- rest of the word, or a symbol
	if after ~= "" then
		local is_word = vim.fn.match(after, [[\k]]) == 0
		add_cursor(".", [[\C\V]] .. (is_word and [[\<]] .. before .. [[\zs]] .. after .. [[\>]] or vim.fn.escape(after, [[\]])))
	end
end, { desc = "Add cursor and go to next occurrence" })
vim.keymap.set("n", "<Esc>", function()
	vim.api.nvim_buf_clear_namespace(0, ns, 0, -1)
end, { desc = "Clear multicursors" })

-- Custom utilities
vim.keymap.set("n", "<leader>l", "<CMD>nohlsearch<CR>", { desc = "Clear search highlights" })
vim.keymap.set("v", "<leader>p", '"_dP', { desc = "Replaces without losing copy register" })
vim.keymap.set("n", "<leader>o", "<CMD>only<CR>", { desc = "Focus on current buffer" })
vim.keymap.set("n", "<leader>R", "<CMD>restart<CR>", { desc = "Restart Neovim" })
vim.keymap.set("n", "<leader>q", "<CMD>q<CR>", { desc = "Quit current buffers" })
vim.keymap.set("n", "<leader>Q", "<CMD>wqa!<CR>", { desc = "Write and Quit all named buffers" })
vim.keymap.set("n", "<leader>K", U.vim.close_hidden_buffers, { desc = "Close all hidden buffers" })
vim.keymap.set("v", "<leader>x", U.vim.expand_selection, { desc = "Expand visual selection" })
vim.keymap.set("v", "<leader>e", U.vim.eval_selection, { desc = "Eval lua visual selection" })
vim.keymap.set({ "n", "x", "o" }, "<A-o>", U.vim.increase_selection, { desc = "Select parent node" })
vim.keymap.set({ "n", "x", "o" }, "<A-i>", U.vim.decrease_selection, { desc = "Select child node" })
vim.keymap.set("n", "<M-,>", "<CMD>t.<CR>", { desc = "Duplicate line" })
