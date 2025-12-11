--[[
  This file is part of darktable,
  copyright (c) 2014 Jérémy Rosen

  darktable is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  darktable is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with darktable.  If not, see <http://www.gnu.org/licenses/>.
]]
--[[
user comment in UI
Shows EXIF user comment data

INSTALLATION
Make sure to save dkjson.lua in the lua search path. Typically in %localappdata%/darktable/lua. There
is a download link at https://dkolf.de/dkjson-lua/.

USAGE
* select a single file

Adds a widget to display the user comment field of the EXIF metadata. This is normally used by AI
generated images to store the prompt or workflow that it was created from.
AI tools such as ComfyUI may contain a lot of JSON data, enabling "extract AI prompt" will attempt
to show just the CLIPTextEncode data. If the workflow didn't use CLIPTextEncode for prompt data
then turn on "extract AI prompt" and manually locate the data yourself.


]]
local dt = require "darktable"
local du = require "lib/dtutils"
local dd = require "lib/dtutils.debug"
local dkjson = require("dkjson")

du.check_min_api_version("7.0.0", "image_path_in_ui")

local gettext = dt.gettext.gettext

local function _(msgid)
  return gettext(msgid)
end

-- return data structure for script_manager

local script_data = {}
local byte_align = "MM"

script_data.metadata = {
  name = _("view EXIF user comment"),
  purpose = _("display EXIF UserComment in the UI"),
  author = "Terry King",
  help = ""
}

script_data.destroy = nil        -- function to destory the script
script_data.destroy_method = nil -- set to hide for libs since we can't destroy them commpletely yet
script_data.restart = nil        -- how to restart the (lib) script after it's been hidden - i.e. make it visible again
script_data.show = nil           -- only required for libs since the destroy_method only hides them

local ipiu = {}
ipiu.module_installed = false
ipiu.event_registered = false

local user_textbox = dt.new_widget("text_view") {
  text = "", -- will be filled later
  editable = false,
}
local reset_widget
local user_button = dt.new_widget("check_button") {
  label = _("extract prompt from json"),
  value = false,
  tooltip = _("Will attempt to find the prompt, fails back to raw data."),
  clicked_callback = function()
    reset_widget()
  end
}

local function install_module()
  if not ipiu.module_installed then
    dt.register_lib("user_comment_no_ui", _("exif user comment"), true, true, {
        [dt.gui.views.lighttable] = { "DT_UI_CONTAINER_PANEL_RIGHT_CENTER", 100 },
        [dt.gui.views.darkroom] = { "DT_UI_CONTAINER_PANEL_LEFT_CENTER", 100 }
      },
      dt.new_widget("box")
      {
        orientation = "vertical",
        user_button,
        user_textbox,

      }
    )
    ipiu.module_installed = true
  end
end

local function readLong(file)
  local bytes = file:read(4)
  if not bytes then return nil end
  if byte_align == "MM" then
    return bytes:byte(1) * 0x1000000 +
        bytes:byte(2) * 0x10000 +
        bytes:byte(3) * 0x100 +
        bytes:byte(4)
  else
    return bytes:byte(4) * 0x1000000 +
        bytes:byte(3) * 0x10000 +
        bytes:byte(2) * 0x100 +
        bytes:byte(1)
  end
end

local function readWord(file)
  local bytes = file:read(2)
  if not bytes then return nil end
  if byte_align == "MM" then
    return bytes:byte(1) * 256 + bytes:byte(2)
  else
    return bytes:byte(2) * 256 + bytes:byte(1)
  end
end

local function readText(file, n)
  return file:read(n)
end

local function parse_png(file)
  local size = file:seek("end")
  file:seek("set", 8)
  local meta = ""
  byte_align = "MM"
  local foundtext = nil
  while file:seek() < size do
    -- Read chunk length (4 bytes, big-endian)
    local chunkLength = readLong(file)
    dd.dprint(chunkLength)
    -- Read chunk type (4 ASCII chars)
    local chunkType = file:read(4)
    dd.dprint(chunkType)
    if not chunkType or #chunkType < 4 then break end


    if chunkType == "IEND" then
      break
    end

    if chunkType == "tEXt" or chunkType == "iTXt" then
      local tEXt = file:read(chunkLength)
      local meta_add = ""

      -- ComfyUI prompt JSON: "prompt\0{json}" pattern
      if tEXt:sub(1, 7) == "prompt\0" then
        meta_add = tEXt:sub(8)
        -- Try JSON pretty-print via dkjson if present
        local ok, res = pcall(function()
          local json = dkjson.decode(meta_add)
          if json then
            if user_button.value then
              local text = ""
              for _, v in pairs(json) do
                for j, w in pairs(v) do
                  if w == "CLIPTextEncode" then
                    text = text .. v.inputs.text .. "\r"
                    foundtext = true
                  end
                end
              end

              if #text > 0 then
                return text
              else
                return dkjson.encode(json, { indent = true })
              end
            else
              return dkjson.encode(json, { indent = true })
            end
          end
        end)


        if ok and res then
          meta_add = res
        end
        -- parameters block
      elseif tEXt:sub(1, 10) == "parameters" then
        local x = 12
        while x <= #tEXt and tEXt:byte(x) < 32 do
          x = x + 1
        end
        meta_add = tEXt:sub(x)
      else
        if not foundtext then
          -- Replace zeros with spaces for standard tEXt
          meta_add = tEXt:gsub("\0", " ")
        end
      end
      meta = meta .. meta_add .. "\n"
    else
      -- skip non-text chunk
      dd.dprint("advance "..tostring(chunkLength))
      file:seek("cur", chunkLength)
    end
    -- skip CRC
    file:read(4)
  end
  return meta
end

local function parse_webp(file)
  local size = file:seek("end")
  file:seek("set", 4)   -- fs.seek(4, 0)
  byte_align        = "II"
  local chunkLength = readLong(file)
  local chunkType   = readText(file, 4)
  local fixed

  if chunkType ~= "WEBP" then
    return nil
  end

  local userComment    = ""
  local meta           = ""
  local buff
  local usercommenttag = "\x92\x86"
  local exiftag        = "\x87\x69"

  while true do
    chunkType = readText(file, 4)
    if not chunkType then break end

    buff = readLong(file)
    if not buff then break end

    if chunkType == "EXIF" then
      local startOffset = file:seek()

      byte_align = readText(file, 2)          -- "MM" or "II"
      fixed = readText(file, 2)               -- fixed 002A
      local dataOffset = readLong(file)       -- offset to IFD0

      while true do
        -- number of IFD entries
        local dir = readWord(file)
        if not dir then break end

        for i = 1, dir do
          local tt = readText(file, 2)          -- Tag type
          if byte_align == "II" then            -- little endian swap
            tt = string.char(tt:byte(2)) .. string.char(tt:byte(1))
          end

          local dataType = readWord(file)
          local componentCount = readLong(file)
          local data = readLong(file)

          -- compare tt with exiftag
          if tt == exiftag then
            local savePos = file:seek()

            file:seek("set", startOffset + data)
            local subDirCount = readWord(file)             -- number of entries
            for j = 1, subDirCount do
              local tt2 = readText(file, 2)
              if byte_align == "II" then
                tt2 = string.char(tt2:byte(2)) .. string.char(tt2:byte(1))
              end

              local dt = readWord(file)
              local ccount = readLong(file)
              local d = readLong(file)

              if tt2 == usercommenttag then
                local tmpPos = file:seek()
                file:seek("set", startOffset + d)
                userComment = readText(file, ccount)

                if userComment:sub(1, 7) == "UNICODE" then
                  local o = 10
                  meta = ""

                  -- Delphi logic: treat as UTF-16, skip header
                  while o < #userComment do
                    local b1 = userComment:byte(o)
                    local b2 = userComment:byte(o + 1)
                    -- convert UTF-16LE to ASCII if possible
                    meta = meta .. string.char(b1)
                    o = o + 2
                  end
                else
                  meta = userComment
                end

                file:seek("set", tmpPos)
              end
            end

            file:seek("set", savePos)
          end
        end

        local offsettonext = readLong(file)
        if offsettonext == 0 then
          break
        end

        file:seek("set", startOffset + offsettonext)
      end

      buff = 0
    end

    -- Word alignment
    if buff % 2 == 1 then
      buff = buff + 1
    end
    dd.dprint(buff)
    dd.dprint(file:seek())
    dd.dprint(size)

    file:seek("cur", buff)

    if file:seek() >= size then
      dd.dprint("Done")
      break
    end
  end

  return meta
end

local function parse_jpeg(file)
  local exiftag         = "\x87\x69" -- EXIF IFD pointer
  local usercommenttag  = "\x92\x86" -- UserComment tag
  local app1marker      = "\xFF\xE1"
  local jpegstartimage  = "\xFF\xD8"
  local jpegstartimage2 = "\xFF\xD9"
  local exifID          = "Exif\0\0"

  --------------------------------------------------------
  -- UTF16 → ASCII helper (for "UNICODE\0" UserComment)
  --------------------------------------------------------
  local function parseUserCommentData(data)
    if data:sub(1, 7) == "UNICODE" then
      -- Skip "UNICODE\0" (8 bytes) + 1 extra byte = start at 9
      local pos = 10
      local out = {}
      while pos < #data do
        out[#out + 1] = string.char(data:byte(pos))
        pos = pos + 2     -- UTF-16 LE
      end
      return table.concat(out)
    end
    return data
  end

  local size = file:seek("end")
  local meta = ""

  file:seek("set", 2)   -- skip SOI marker
  local done = false

  while true do
    local chunkType = readText(file, 2)
    if not chunkType then break end

    local chunkLength = readWord(file)
    if not chunkLength then break end

    -- Stop at start of image or end
    if chunkType == jpegstartimage or chunkType == jpegstartimage2 then
      break
    end

    if chunkType == app1marker then

      -- Read EXIF header
      local exifHeader = readText(file, 6)
      if exifHeader == exifID then
        local startOffset = file:seek()
        byte_align = readText(file, 2)         -- "MM" or "II"
        readText(file, 2)                           -- fixed 0x002A
        local dataOffset = readLong(file)           -- offset to IFD0

        file:seek("set", startOffset + dataOffset)

        -- Start reading IFD0 directory
        while true do
          local dirCount = readWord(file)
          if not dirCount then break end

          for i = 1, dirCount do
            local tt = readText(file, 2)
            if byte_align == "II" then
              tt = string.char(tt:byte(2), tt:byte(1))
            end

            local dataType = readWord(file)
            local componentCount = readLong(file)
            local data = readLong(file)

            -- EXIF IFD pointer?
            if tt == exiftag then
              local savePos = file:seek()

              file:seek("set", startOffset + data)

              local exifDirCount = readWord(file)
              for j = 1, exifDirCount do
                local tt2 = readText(file, 2)
                if byte_align == "II" then
                  tt2 = string.char(tt2:byte(2), tt2:byte(1))
                end

                local dt = readWord(file)
                local ccount = readLong(file)
                local d = readLong(file)

                if tt2 == usercommenttag then
                  -- Move to actual UserComment data
                  local savePos2 = file:seek()
                  file:seek("set", startOffset + d)
                  local data = readText(file, ccount)
                  meta = parseUserCommentData(data)
                  file:seek("set", savePos2)
                end
              end

              file:seek("set", savePos)
            end
          end

          local offsetToNext = readLong(file)
          if offsetToNext == 0 then
            done = true
            break
          end

          file:seek("set", startOffset + offsetToNext)
        end
      else
        -- Not real EXIF, skip APP1 payload
        file:seek("cur", chunkLength - 8)
      end
    else
      -- skip chunk
      file:seek("cur", chunkLength - 2)
    end

    if done then break end
    if file:seek() >= size then break end
  end

  return meta
end

local function processfile(path)
  local file       = io.open(path, "rb")
  local header     = file:read(8)
  local jpegheader = string.char(0xFF, 0xD8)
  local riffheader = "RIFF"
  local pngheader  = string.char(137, 80, 78, 71, 13, 10, 26, 10)
  local meta       = ""
  if header:sub(1, 2) == jpegheader then
    meta = parse_jpeg(file)
  elseif header:sub(1, 4) == riffheader then
    meta = parse_webp(file)
  elseif header:sub(1, 8) == pngheader then
    meta = parse_png(file)
  end
  file:close()
  return meta
end

reset_widget = function()
  local selection = dt.gui.selection()
  dt.print(#selection)
  if #selection ~= 1 then
    return
  end
  local _, v = next(selection)
  local fullpath = tostring(v)
  dd.dprint(fullpath)
  local meta = processfile(fullpath)
  user_textbox.text = meta
end


local function destroy()
  dt.gui.libs["user_comment_no_ui"].visible = false
  dt.destroy_event("ipiu", "mouse-over-image-changed")
end

local function restart()
  dt.register_event("ipiu", "mouse-over-image-changed", reset_widget);
  dt.gui.libs["user_comment_no_ui"].visible = true
end

local function show()
  dt.gui.libs["user_comment_no_ui"].visible = true
end

user_textbox.reset_callback = reset_widget

if dt.gui.current_view().id == "lighttable" then
  install_module()
else
  if not ipiu.event_registered then
    dt.register_event(
      "ipiu", "view-changed",
      function(event, old_view, new_view)
        if new_view.name == "lighttable" and old_view.name == "darkroom" then
          install_module()
        end
      end
    )
    ipiu.event_registered = true
  end
end

dt.register_event("mymodule", "selection-changed", reset_widget)


script_data.destroy = destroy
script_data.restart = restart
script_data.destroy_method = "hide"
script_data.show = show

return script_data
