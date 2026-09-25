/*
 * lua_dhtdns.c — APE launcher: Lua 5.4 + dhtmod + embedded Lua sources.
 *
 * Enregistre `dhtmod` et les modules .lua précompilés dans package.preload,
 * puis appelle `require("dhtdns").main()`. `arg[0]` vaut "embedded" afin que
 * dhtdns.moon ne s'auto-exécute pas à l'import.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <lauxlib.h>
#include <lua.h>
#include <lualib.h>

extern int luaopen_dhtmod(lua_State *L);

struct embedded_module {
  const char *name;
  const unsigned char *data;
  unsigned long size;
};

extern const struct embedded_module embedded_modules[];
extern const unsigned long embedded_modules_count;

static int load_embedded_module(lua_State *L) {
  lua_Integer index = lua_tointeger(L, lua_upvalueindex(1));
  if (index < 1 || (unsigned long)index > embedded_modules_count)
    return luaL_error(L, "invalid embedded module index");
  const struct embedded_module *m = &embedded_modules[index - 1];
  if (luaL_loadbuffer(L, (const char *)m->data, m->size, m->name) != 0)
    return lua_error(L);
  lua_call(L, 0, 1);
  return 1;
}

static void register_embedded(lua_State *L) {
  lua_getglobal(L, "package");
  lua_getfield(L, -1, "preload");
  for (unsigned long i = 0; i < embedded_modules_count; i++) {
    lua_pushinteger(L, (lua_Integer)(i + 1));
    lua_pushcclosure(L, load_embedded_module, 1);
    lua_setfield(L, -2, embedded_modules[i].name);
  }
  lua_pop(L, 2);
  lua_getglobal(L, "package");
  lua_pushstring(L, "");
  lua_setfield(L, -2, "path");
  lua_pushstring(L, "");
  lua_setfield(L, -2, "cpath");
  lua_pop(L, 1);
}

static void set_arguments(lua_State *L, int argc, char **argv) {
  lua_createtable(L, argc, 0);
  lua_pushstring(L, "embedded");
  lua_rawseti(L, -2, 0);
  for (int i = 1; i < argc; i++) {
    lua_pushstring(L, argv[i]);
    lua_rawseti(L, -2, i);
  }
  lua_setglobal(L, "arg");
}

int main(int argc, char **argv) {
  lua_State *L = luaL_newstate();
  if (!L) {
    fputs("dhtdns-poc: unable to create Lua state\n", stderr);
    return 1;
  }
  luaL_openlibs(L);
  luaL_requiref(L, "dhtmod", luaopen_dhtmod, 1);
  lua_pop(L, 1);
  register_embedded(L);
  set_arguments(L, argc, argv);

  lua_getglobal(L, "require");
  lua_pushstring(L, "dhtdns");
  if (lua_pcall(L, 1, 1, 0) != 0) {
    fprintf(stderr, "dhtdns: %s\n", lua_tostring(L, -1));
    lua_close(L);
    return 1;
  }
  lua_getfield(L, -1, "main");
  if (!lua_isfunction(L, -1)) {
    fputs("dhtdns: module has no main()\n", stderr);
    lua_close(L);
    return 1;
  }
  if (lua_pcall(L, 0, 1, 0) != 0) {
    fprintf(stderr, "dhtdns: %s\n", lua_tostring(L, -1));
    lua_close(L);
    return 1;
  }
  int rc = (int)luaL_optinteger(L, -1, 0);
  lua_close(L);
  return rc;
}
