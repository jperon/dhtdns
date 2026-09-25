#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <lauxlib.h>
#include <lua.h>
#include <lualib.h>
#include <netinet/in.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/random.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#include <monocypher.h>

#include "embedded_sources.h"

static size_t check_size(lua_State *L, int index)
{
  lua_Integer value = luaL_checkinteger(L, index);
  if (value < 0) {
    luaL_error(L, "expected non-negative size at argument %d", index);
  }
  return (size_t)value;
}

static const uint8_t *check_bytes(lua_State *L, int index, size_t expected, size_t *length)
{
  size_t actual;
  const char *value = luaL_checklstring(L, index, &actual);
  if (expected != 0 && actual != expected) {
    luaL_error(L, "expected %lu bytes at argument %d, got %lu", (unsigned long)expected, index, (unsigned long)actual);
  }
  if (length) {
    *length = actual;
  }
  return (const uint8_t *)value;
}

static void push_bytes(lua_State *L, const uint8_t *bytes, size_t length)
{
  if (length == 0) {
    lua_pushliteral(L, "");
  } else {
    lua_pushlstring(L, (const char *)bytes, length);
  }
}

static int embedded_access(lua_State *L)
{
  const char *path = luaL_checkstring(L, 1);
  lua_pushboolean(L, access(path, F_OK) == 0);
  return 1;
}

static int embedded_mkdir(lua_State *L)
{
  const char *path = luaL_checkstring(L, 1);
  lua_pushboolean(L, mkdir(path, 0755) == 0);
  return 1;
}

static int embedded_gethostname(lua_State *L)
{
  char hostname[256];
  if (gethostname(hostname, sizeof(hostname)) != 0) {
    lua_pushliteral(L, "dhtdns");
    return 1;
  }
  lua_pushstring(L, hostname);
  return 1;
}

static int embedded_inet_pton(lua_State *L)
{
  int family = (int)luaL_checkinteger(L, 1);
  const char *address = luaL_checkstring(L, 2);
  size_t size = family == AF_INET ? 4 : 16;
  uint8_t raw[16];
  if (inet_pton(family, address, raw) != 1) {
    lua_pushnil(L);
    return 1;
  }
  push_bytes(L, raw, size);
  return 1;
}

static int embedded_inet_ntop(lua_State *L)
{
  int family = (int)luaL_checkinteger(L, 1);
  size_t size;
  const uint8_t *raw = check_bytes(L, 2, 0, &size);
  size_t expected = family == AF_INET ? 4 : 16;
  char address[INET6_ADDRSTRLEN];
  if (size != expected || inet_ntop(family, raw, address, sizeof(address)) == NULL) {
    lua_pushnil(L);
    return 1;
  }
  lua_pushstring(L, address);
  return 1;
}

static int embedded_clock(lua_State *L)
{
  struct timespec timestamp;
  if (clock_gettime(CLOCK_MONOTONIC, &timestamp) != 0) {
    lua_pushnil(L);
    return 1;
  }
  lua_pushnumber(L, (lua_Number)timestamp.tv_sec + (lua_Number)timestamp.tv_nsec / 1000000000.0);
  return 1;
}

static int parse_endpoint(const char *text, struct sockaddr_in6 *address)
{
  const char *closing = strchr(text, ']');
  if (text[0] != '[' || closing == NULL || closing[1] != ':') {
    return 0;
  }
  size_t host_length = (size_t)(closing - text - 1);
  if (host_length == 0 || host_length >= INET6_ADDRSTRLEN) {
    return 0;
  }
  char host[INET6_ADDRSTRLEN];
  memcpy(host, text + 1, host_length);
  host[host_length] = '\0';
  char *end = NULL;
  unsigned long port = strtoul(closing + 2, &end, 10);
  if (end == closing + 2 || *end != '\0' || port == 0 || port > 65535) {
    return 0;
  }
  memset(address, 0, sizeof(*address));
  address->sin6_family = AF_INET6;
  address->sin6_port = htons((uint16_t)port);
  return inet_pton(AF_INET6, host, &address->sin6_addr) == 1;
}

static int parse_endpoint2(const char *host, int port, struct sockaddr_in6 *address);

static int embedded_socket_open(lua_State *L)
{
  const char *host = luaL_checkstring(L, 1);
  int port = (int)luaL_checkinteger(L, 2);
  struct sockaddr_in6 address;
  if (port < 0 || port > 65535 || !parse_endpoint2(host, port, &address)) {
    lua_pushnil(L);
    lua_pushliteral(L, "invalid IPv6 endpoint");
    return 2;
  }
  int fd = socket(AF_INET6, SOCK_DGRAM, 0);
  if (fd < 0) {
    lua_pushnil(L);
    lua_pushstring(L, strerror(errno));
    return 2;
  }
  int one = 1;
  if (setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one)) != 0 || fcntl(fd, F_SETFL, O_NONBLOCK) < 0 || bind(fd, (const struct sockaddr *)&address, sizeof(address)) != 0) {
    close(fd);
    lua_pushnil(L);
    lua_pushstring(L, strerror(errno));
    return 2;
  }
  lua_pushinteger(L, fd);
  return 1;
}

static int parse_endpoint2(const char *host, int port, struct sockaddr_in6 *address)
{
  const char *start = host;
  size_t length = strlen(host);
  if (length >= 2 && host[0] == '[' && host[length - 1] == ']') {
    start++;
    length -= 2;
  }
  if (length == 0 || length >= INET6_ADDRSTRLEN) {
    return 0;
  }
  char normalized[INET6_ADDRSTRLEN];
  memcpy(normalized, start, length);
  normalized[length] = '\0';
  memset(address, 0, sizeof(*address));
  address->sin6_family = AF_INET6;
  address->sin6_port = htons((uint16_t)port);
  return inet_pton(AF_INET6, normalized, &address->sin6_addr) == 1;
}

static int format_endpoint(const struct sockaddr_in6 *address, char *output, size_t size)
{
  char host[INET6_ADDRSTRLEN];
  if (inet_ntop(AF_INET6, &address->sin6_addr, host, sizeof(host)) == NULL) {
    return 0;
  }
  return snprintf(output, size, "[%s]:%u", host, (unsigned int)ntohs(address->sin6_port)) > 0;
}

static int embedded_socket_local(lua_State *L)
{
  int fd = (int)luaL_checkinteger(L, 1);
  struct sockaddr_in6 address;
  socklen_t length = sizeof(address);
  char endpoint[INET6_ADDRSTRLEN + 16];
  if (getsockname(fd, (struct sockaddr *)&address, &length) != 0 || !format_endpoint(&address, endpoint, sizeof(endpoint))) {
    lua_pushnil(L);
    return 1;
  }
  lua_pushstring(L, endpoint);
  return 1;
}

static int embedded_socket_recv(lua_State *L)
{
  int fd = (int)luaL_checkinteger(L, 1);
  uint8_t buffer[65536];
  struct sockaddr_in6 source;
  socklen_t source_length = sizeof(source);
  ssize_t count = recvfrom(fd, buffer, sizeof(buffer), 0, (struct sockaddr *)&source, &source_length);
  if (count <= 0) {
    lua_pushnil(L);
    return 1;
  }
  char endpoint[INET6_ADDRSTRLEN + 16];
  if (!format_endpoint(&source, endpoint, sizeof(endpoint))) {
    lua_pushnil(L);
    return 1;
  }
  lua_pushlstring(L, (const char *)buffer, (size_t)count);
  lua_pushstring(L, endpoint);
  return 2;
}

static int embedded_socket_send(lua_State *L)
{
  int fd = (int)luaL_checkinteger(L, 1);
  size_t data_size;
  const char *data = luaL_checklstring(L, 2, &data_size);
  const char *endpoint = luaL_checkstring(L, 3);
  struct sockaddr_in6 address;
  if (!parse_endpoint(endpoint, &address)) {
    lua_pushnil(L);
    lua_pushliteral(L, "invalid IPv6 endpoint");
    return 2;
  }
  ssize_t count = sendto(fd, data, data_size, 0, (const struct sockaddr *)&address, sizeof(address));
  if (count < 0) {
    lua_pushnil(L);
    lua_pushstring(L, strerror(errno));
    return 2;
  }
  lua_pushinteger(L, count);
  return 1;
}

static int embedded_poll(lua_State *L)
{
  lua_Integer item_count = luaL_checkinteger(L, 1);
  int timeout = (int)luaL_checkinteger(L, 3);
  if (item_count < 0 || item_count > 1024) {
    return luaL_error(L, "invalid poll item count");
  }
  struct pollfd *items = item_count == 0 ? NULL : calloc((size_t)item_count, sizeof(*items));
  if (item_count != 0 && items == NULL) {
    return luaL_error(L, "unable to allocate poll items");
  }
  for (lua_Integer i = 0; i < item_count; ++i) {
    lua_rawgeti(L, 2, (int)(i + 1));
    lua_rawgeti(L, -1, 1);
    items[i].fd = (int)luaL_checkinteger(L, -1);
    lua_pop(L, 1);
    lua_rawgeti(L, -1, 2);
    items[i].events = (short)luaL_checkinteger(L, -1);
    lua_pop(L, 2);
  }
  int result = poll(items, (nfds_t)item_count, timeout);
  if (result < 0) {
    free(items);
    lua_pushnil(L);
    lua_pushinteger(L, errno);
    return 2;
  }
  lua_createtable(L, result, 0);
  int ready = 0;
  for (lua_Integer i = 0; i < item_count; ++i) {
    if (items[i].revents != 0) {
      lua_pushinteger(L, items[i].fd);
      lua_rawseti(L, -2, ++ready);
    }
  }
  free(items);
  return 1;
}

static int embedded_close(lua_State *L)
{
  int fd = (int)luaL_checkinteger(L, 1);
  lua_pushboolean(L, close(fd) == 0);
  return 1;
}

static int embedded_blake2b(lua_State *L)
{
  size_t message_size;
  size_t hash_size = check_size(L, 2);
  const uint8_t *message = check_bytes(L, 1, 0, &message_size);
  if (hash_size == 0 || hash_size > 64) {
    return luaL_error(L, "invalid BLAKE2b output size");
  }
  uint8_t hash[64];
  crypto_blake2b(hash, hash_size, message, message_size);
  push_bytes(L, hash, hash_size);
  return 1;
}

static int embedded_blake2b_keyed(lua_State *L)
{
  size_t key_size;
  size_t message_size;
  size_t hash_size = check_size(L, 3);
  const uint8_t *key = check_bytes(L, 1, 0, &key_size);
  const uint8_t *message = check_bytes(L, 2, 0, &message_size);
  if (hash_size == 0 || hash_size > 64) {
    return luaL_error(L, "invalid BLAKE2b output size");
  }
  uint8_t hash[64];
  crypto_blake2b_keyed(hash, hash_size, key, key_size, message, message_size);
  push_bytes(L, hash, hash_size);
  return 1;
}

static int embedded_aead_lock(lua_State *L)
{
  size_t ad_size;
  size_t text_size;
  const uint8_t *key = check_bytes(L, 1, 32, NULL);
  const uint8_t *nonce = check_bytes(L, 2, 24, NULL);
  const uint8_t *ad = check_bytes(L, 3, 0, &ad_size);
  const uint8_t *plaintext = check_bytes(L, 4, 0, &text_size);
  uint8_t *ciphertext = text_size == 0 ? NULL : malloc(text_size);
  uint8_t mac[16];
  if (text_size != 0 && ciphertext == NULL) {
    return luaL_error(L, "unable to allocate ciphertext");
  }
  crypto_aead_lock(ciphertext, mac, key, nonce, ad, ad_size, plaintext, text_size);
  push_bytes(L, ciphertext, text_size);
  push_bytes(L, mac, sizeof(mac));
  free(ciphertext);
  return 2;
}

static int embedded_aead_unlock(lua_State *L)
{
  size_t ad_size;
  size_t text_size;
  const uint8_t *key = check_bytes(L, 1, 32, NULL);
  const uint8_t *nonce = check_bytes(L, 2, 24, NULL);
  const uint8_t *ad = check_bytes(L, 3, 0, &ad_size);
  const uint8_t *ciphertext = check_bytes(L, 4, 0, &text_size);
  const uint8_t *mac = check_bytes(L, 5, 16, NULL);
  uint8_t *plaintext = text_size == 0 ? NULL : malloc(text_size);
  if (text_size != 0 && plaintext == NULL) {
    return luaL_error(L, "unable to allocate plaintext");
  }
  int result = crypto_aead_unlock(plaintext, mac, key, nonce, ad, ad_size, ciphertext, text_size);
  if (result == 0) {
    push_bytes(L, plaintext, text_size);
  } else {
    lua_pushnil(L);
  }
  free(plaintext);
  return 1;
}

static int embedded_verify16(lua_State *L)
{
  const uint8_t *a = check_bytes(L, 1, 16, NULL);
  const uint8_t *b = check_bytes(L, 2, 16, NULL);
  lua_pushboolean(L, crypto_verify16(a, b) == 0);
  return 1;
}

static int embedded_verify32(lua_State *L)
{
  const uint8_t *a = check_bytes(L, 1, 32, NULL);
  const uint8_t *b = check_bytes(L, 2, 32, NULL);
  lua_pushboolean(L, crypto_verify32(a, b) == 0);
  return 1;
}

static int embedded_verify64(lua_State *L)
{
  const uint8_t *a = check_bytes(L, 1, 64, NULL);
  const uint8_t *b = check_bytes(L, 2, 64, NULL);
  lua_pushboolean(L, crypto_verify64(a, b) == 0);
  return 1;
}

static int embedded_random_bytes(lua_State *L)
{
  size_t size = check_size(L, 1);
  uint8_t *buffer = size == 0 ? NULL : malloc(size);
  if (size != 0 && buffer == NULL) {
    return luaL_error(L, "unable to allocate random bytes");
  }
  size_t filled = 0;
  while (filled < size) {
    ssize_t result = getrandom(buffer + filled, size - filled, 0);
    if (result < 0) {
      free(buffer);
      lua_pushnil(L);
      return 1;
    }
    filled += (size_t)result;
  }
  push_bytes(L, buffer, size);
  free(buffer);
  return 1;
}

static int embedded_wipe(lua_State *L)
{
  size_t size;
  const uint8_t *value = check_bytes(L, 1, 0, &size);
  if (size != 0) {
    uint8_t *copy = malloc(size);
    if (copy == NULL) {
      return luaL_error(L, "unable to allocate wipe buffer");
    }
    memcpy(copy, value, size);
    crypto_wipe(copy, size);
    free(copy);
  }
  return 0;
}

static void set_embedded_function(lua_State *L, const char *name, lua_CFunction function)
{
  lua_pushcfunction(L, function);
  lua_setfield(L, -2, name);
}

static void register_embedded_libc(lua_State *L)
{
  lua_createtable(L, 0, 12);
  set_embedded_function(L, "access", embedded_access);
  set_embedded_function(L, "mkdir", embedded_mkdir);
  set_embedded_function(L, "gethostname", embedded_gethostname);
  set_embedded_function(L, "inet_pton", embedded_inet_pton);
  set_embedded_function(L, "inet_ntop", embedded_inet_ntop);
  set_embedded_function(L, "clock", embedded_clock);
  set_embedded_function(L, "socket_open", embedded_socket_open);
  set_embedded_function(L, "socket_local", embedded_socket_local);
  set_embedded_function(L, "socket_recv", embedded_socket_recv);
  set_embedded_function(L, "socket_send", embedded_socket_send);
  set_embedded_function(L, "poll", embedded_poll);
  set_embedded_function(L, "close", embedded_close);
  lua_setglobal(L, "DHTDNS_EMBEDDED_LIBC");
}

static void register_embedded_monocypher(lua_State *L)
{
  lua_createtable(L, 0, 9);
  set_embedded_function(L, "blake2b", embedded_blake2b);
  set_embedded_function(L, "blake2b_keyed", embedded_blake2b_keyed);
  set_embedded_function(L, "aead_lock", embedded_aead_lock);
  set_embedded_function(L, "aead_unlock", embedded_aead_unlock);
  set_embedded_function(L, "verify16", embedded_verify16);
  set_embedded_function(L, "verify32", embedded_verify32);
  set_embedded_function(L, "verify64", embedded_verify64);
  set_embedded_function(L, "random_bytes", embedded_random_bytes);
  set_embedded_function(L, "wipe", embedded_wipe);
  lua_setglobal(L, "DHTDNS_EMBEDDED_MONOCYPHER");
}

static int load_embedded_module(lua_State *L)
{
  lua_Integer index = lua_tointeger(L, lua_upvalueindex(1));
  if (index < 1 || (unsigned long)index > embedded_modules_count) {
    return luaL_error(L, "invalid embedded module index");
  }

  const struct embedded_module *module = &embedded_modules[index - 1];
  if (luaL_loadbuffer(L, (const char *)module->data, module->size, module->name) != 0) {
    return lua_error(L);
  }
  lua_call(L, 0, 1);
  return 1;
}

static void register_embedded_modules(lua_State *L)
{
  lua_getglobal(L, "package");
  lua_getfield(L, -1, "preload");
  for (unsigned long i = 0; i < embedded_modules_count; ++i) {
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
  lua_pushstring(L, "");
  lua_setfield(L, -2, "moonpath");
  lua_pop(L, 1);
}

static void set_arguments(lua_State *L, int argc, char **argv)
{
  lua_createtable(L, argc, 0);
  lua_pushstring(L, "embedded");
  lua_rawseti(L, -2, 0);
  for (int i = 1; i < argc; ++i) {
    lua_pushstring(L, argv[i]);
    lua_rawseti(L, -2, i);
  }
  lua_setglobal(L, "arg");
}

int main(int argc, char **argv)
{
  lua_State *L = luaL_newstate();
  if (!L) {
    fputs("dhtdns: impossible d'initialiser LuaJIT\n", stderr);
    return 1;
  }

  luaL_openlibs(L);
  register_embedded_libc(L);
  register_embedded_monocypher(L);
  register_embedded_modules(L);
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
    fputs("dhtdns: module dhtdns sans fonction main\n", stderr);
    lua_close(L);
    return 1;
  }
  if (lua_pcall(L, 0, 0, 0) != 0) {
    fprintf(stderr, "dhtdns: %s\n", lua_tostring(L, -1));
    lua_close(L);
    return 1;
  }

  lua_close(L);
  return 0;
}
