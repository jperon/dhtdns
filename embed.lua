local output_c = assert(arg[1], "usage: embed.lua OUTPUT.c OUTPUT.h LIST")
local output_h = assert(arg[2], "usage: embed.lua OUTPUT.c OUTPUT.h LIST")
local list_path = assert(arg[3], "usage: embed.lua OUTPUT.c OUTPUT.h LIST")
local modules = {}

for line in io.lines(list_path) do
  if line ~= "" then
    local name, path = line:match("^([^=]+)=(.*)$")
    assert(name and path, "invalid module entry: " .. line)
    local file = assert(io.open(path, "rb"))
    modules[#modules + 1] = { name = name, data = file:read("*a") }
    file:close()
  end
end

local c = assert(io.open(output_c, "w"))
c:write("#include \"embedded_sources.h\"\n")
for index, module in ipairs(modules) do
  c:write("static const unsigned char embedded_module_" .. index .. "[] = {")
  for index = 1, #module.data do
    if index > 1 and (index - 1) % 12 == 0 then
      c:write("\n  ")
    end
    c:write(string.format("0x%02x,", string.byte(module.data, index)))
  end
  c:write("};\n")
end
c:write("const struct embedded_module embedded_modules[] = {\n")
for index, module in ipairs(modules) do
  c:write(string.format("  { \"%s\", embedded_module_%d, sizeof(embedded_module_%d) },\n", module.name, index, index))
end
c:write("};\n")
c:write("const unsigned long embedded_modules_count = sizeof(embedded_modules) / sizeof(embedded_modules[0]);\n")
c:close()

local h = assert(io.open(output_h, "w"))
h:write("#ifndef DHTDNS_EMBEDDED_SOURCES_H\n")
h:write("#define DHTDNS_EMBEDDED_SOURCES_H\n\n")
h:write("struct embedded_module {\n")
h:write("  const char *name;\n")
h:write("  const unsigned char *data;\n")
h:write("  unsigned long size;\n")
h:write("};\n\n")
h:write("extern const struct embedded_module embedded_modules[];\n")
h:write("extern const unsigned long embedded_modules_count;\n\n")
h:write("#endif\n")
h:close()
