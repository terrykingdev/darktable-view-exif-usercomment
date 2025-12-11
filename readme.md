# View EXIF user comment in Darktable

AI creation tools like Stable Diffusion and ComfyUI store their generation data in the UserComment tag of the EXIF data. This script plugins shows an 'exif user comment' panel in the lighttable (on right) and darkroom screens (on left).

Generally Stable Diffusion stores positive, negative prompts and all other settings in a single text block. ComfyUI stores data in JSON format and the actual prompt used could be stored in a number of ways, the most common is in a CLIPTextEncode node. If you select 'extract prompt from json' it will attempt to show just the text found in these nodes, if it fails it just displays the whole JSON data.


Enable the lua script support in Darktable and copy the script getusercommentexif.lua to the %LOCALAPPDATA%\darktable\lua\contrib folder. In the scripts section of darktable, select 'contributed' and enable  'view EXIF user comment'.

