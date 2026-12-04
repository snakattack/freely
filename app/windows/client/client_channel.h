#ifndef FREELY_CLIENT_CHANNEL_H
#define FREELY_CLIENT_CHANNEL_H

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>
#include <windows.h>

namespace freely::client {

class ClientChannel {
 public:
  ClientChannel(flutter::BinaryMessenger* messenger, HWND window);
  ~ClientChannel();
  bool HandleMessage(UINT message);

 private:
  class Implementation;
  std::unique_ptr<Implementation> implementation_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

}

#endif
