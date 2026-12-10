// Store provider settings and optional credentials as one OS-protected record.
#pragma once
#include <iterator>
#ifdef __APPLE__
#import <Security/Security.h>
#else
#include <libsecret/secret.h>
#endif

static int providerStore(bool write) {
  std::string data;
  if (write) {
    data.assign(std::istreambuf_iterator<char>(std::cin), {});
    if (data.size() > 65536) return fail("Provider settings are too large");
  }
#ifdef __APPLE__
  @autoreleasepool {
    NSDictionary *query = @{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,
      (__bridge id)kSecAttrService:@"DesktopStorage.provider", (__bridge id)kSecAttrAccount:@"default"};
    OSStatus status;
    if (write) {
      NSData* value = [NSData dataWithBytes:data.data() length:data.size()];
      NSDictionary* change = @{(__bridge id)kSecValueData:value};
      status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)change);
      if (status == errSecItemNotFound) {
        NSMutableDictionary* add = [query mutableCopy]; [add addEntriesFromDictionary:change];
        status = SecItemAdd((__bridge CFDictionaryRef)add, nullptr);
      }
    } else {
      NSMutableDictionary* get = [query mutableCopy]; get[(__bridge id)kSecReturnData] = @YES;
      CFTypeRef result = nullptr;
      status = SecItemCopyMatching((__bridge CFDictionaryRef)get, &result);
      if (status == errSecItemNotFound) return 0;
      if (status == errSecSuccess && result) {
        NSData* value = (__bridge NSData*)result;
        std::cout.write(static_cast<const char*>(value.bytes), value.length);
        CFRelease(result);
      }
    }
    return status == errSecSuccess ? 0 : fail("Could not access the login keychain");
  }
#else
  static const SecretSchema schema = {"org.desktopstorage.Provider", SECRET_SCHEMA_NONE,
      {{"slot", SECRET_SCHEMA_ATTRIBUTE_STRING}, {nullptr, SECRET_SCHEMA_ATTRIBUTE_STRING}}};
  GError* error = nullptr;
  if (write) {
    secret_password_store_sync(&schema, SECRET_COLLECTION_DEFAULT, "Desktop Storage provider",
      data.c_str(), nullptr, &error, "slot", "default", nullptr);
  } else {
    gchar* stored = secret_password_lookup_sync(&schema, nullptr, &error, "slot", "default", nullptr);
    if (stored) { std::cout << stored; secret_password_free(stored); }
  }
  if (error) { g_error_free(error); return fail("Could not access the desktop keyring"); }
  return 0;
#endif
}
