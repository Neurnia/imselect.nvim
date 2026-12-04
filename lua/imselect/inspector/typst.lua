local rules = {
	content = true,
	comment = true,
	string = true,
	code = false,
	math = false,
	raw_span = false,
	raw_blck = false,
	raw_block = false,
	label = false,
	ref = false,
	url = false,
}

local continuous = { ident = true, number = true, ref = true, url = true }
local openers = { ["#"] = false, ["$"] = false, ["("] = false, ["{"] = false, ["["] = true, ['"'] = true }

local function before(row, col, other_row, other_col)
	return row < other_row or row == other_row and col < other_col
end

local function unfinished(node, row, col)
	local first = node:child(0)
	if not first or (first:type() ~= "#" and first:type() ~= "$") then
		return
	end
	-- Complete subexpressions already have nodes. Only the exposed opening
	-- tokens in this error can change the surrounding mode.
	local text, open
	for token in node:iter_children() do
		local start_row, start_col = token:start()
		if not before(start_row, start_col, row, col) then
			break
		end
		local kind = token:type()
		if openers[kind] ~= nil then
			text = openers[kind]
			open = kind ~= "#"
		end
	end
	return text, open
end

local function left_edge(node, row, col, line)
	while node and node:type() ~= "source_file" do
		local end_row, end_col = node:end_()
		if end_row == row and end_col == col then
			local kind = node:type()
			if continuous[kind] then
				return false
			elseif kind == "ERROR" then
				local text = unfinished(node, row, col)
				if text ~= nil then
					return text
				end
			elseif kind == "comment" then
				local start_row, start_col = node:start()
				if start_row == row and line:sub(start_col + 1, start_col + 2) == "//" then
					return true
				end
			end
		end
		node = node:parent()
	end
end

-- Whitespace after an unfinished expression can be outside its error node.
local function preceding_error(root, buffer, row, col)
	local low, high = 0, root:named_child_count() - 1
	while low <= high do
		local mid = math.floor((low + high) / 2)
		local node = root:named_child(mid)
		local start_row, start_col = node:start()
		if before(start_row, start_col, row, col) then
			low = mid + 1
		else
			high = mid - 1
		end
	end
	local node = high >= 0 and root:named_child(high)
	if not node or node:type() ~= "ERROR" then
		return
	end
	local end_row, end_col = node:end_()
	if before(row, col, end_row, end_col) then
		return
	end
	local text, open = unfinished(node, row, col)
	if text == nil or end_row < row and not open then
		return
	end
	local gap = vim.api.nvim_buf_get_text(buffer, end_row, end_col, row, col, {})
	for _, line in ipairs(gap) do
		if line:find("%S") then
			return
		end
	end
	return text
end

return function(buffer)
	local ok, parser = pcall(vim.treesitter.get_parser, buffer, "typst")
	if not ok or not parser then
		return true
	end
	local cursor = vim.api.nvim_win_get_cursor(0)
	local row, col = cursor[1] - 1, cursor[2]
	local parsed, trees = pcall(parser.parse, parser, { row, row + 1 })
	local tree = parsed and trees and trees[1]
	if not tree then
		return true
	end

	local root = tree:root()
	local line = vim.api.nvim_buf_get_lines(buffer, row, row + 1, false)[1] or ""
	if col > 0 then
		local left_col = col - 1 + vim.str_utf_start(line, col)
		local left = root:descendant_for_range(row, left_col, row, col)
		local text = left_edge(left, row, col, line)
		if text ~= nil then
			return text
		end
	end

	local node = root:descendant_for_range(row, col, row, col)
	while node and node ~= root do
		local start_row, start_col = node:start()
		if before(start_row, start_col, row, col) then
			local kind = node:type()
			local text = rules[kind]
			if kind == "ERROR" then
				text = unfinished(node, row, col)
			end
			if text ~= nil then
				return text
			end
		end
		node = node:parent()
	end

	-- A file consisting of an unfinished expression can itself be an error node.
	if root:type() == "ERROR" then
		return unfinished(root, row, col) ~= false
	end
	return preceding_error(root, buffer, row, col) ~= false
end
