// Stream Player: one window at a time, plus a "New window" task on the
// taskbar (right-click the taskbar icon) for when you do want another.
#pragma once

#include <windows.h>
#include <shobjidl.h>
#include <propsys.h>
#include <wchar.h>

// Started with this flag (the taskbar task, or Restart): always open.
static const wchar_t* kNewWindowFlag = L"--new-window";

// True when Stream Player is already open and this copy should just bring
// that window to the front and quit.
static bool StreamPlayerAlreadyRunning(const wchar_t* command_line) {
  // Every copy holds the name, so a plain start after "New window" still
  // finds the open one.
  HANDLE mutex = ::CreateMutexW(nullptr, FALSE, L"Local\\StreamPlayer.SingleWindow");
  const bool exists = mutex != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS;
  if (!exists || (command_line != nullptr && wcsstr(command_line, kNewWindowFlag) != nullptr)) {
    return false;  // the handle stays open for as long as this copy runs
  }
  HWND window = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"Stream Player");
  if (window != nullptr) {
    // It may be hidden in the tray or minimised.
    ::ShowWindow(window, ::IsIconic(window) ? SW_RESTORE : SW_SHOW);
    ::SetForegroundWindow(window);
  }
  return true;
}

// The taskbar jump list: right-click the icon -> "New window".
static void StreamPlayerAddJumpList() {
  wchar_t exe[MAX_PATH];
  if (::GetModuleFileNameW(nullptr, exe, MAX_PATH) == 0) return;

  ICustomDestinationList* list = nullptr;
  if (FAILED(::CoCreateInstance(CLSID_DestinationList, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&list)))) return;
  UINT min_slots = 0;
  IObjectArray* removed = nullptr;
  if (SUCCEEDED(list->BeginList(&min_slots, IID_PPV_ARGS(&removed)))) {
    IObjectCollection* tasks = nullptr;
    IShellLinkW* link = nullptr;
    if (SUCCEEDED(::CoCreateInstance(CLSID_EnumerableObjectCollection, nullptr, CLSCTX_INPROC_SERVER,
                                     IID_PPV_ARGS(&tasks))) &&
        SUCCEEDED(::CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&link)))) {
      link->SetPath(exe);
      link->SetArguments(kNewWindowFlag);
      link->SetIconLocation(exe, 0);
      link->SetDescription(L"Open another Stream Player window");
      IPropertyStore* props = nullptr;
      if (SUCCEEDED(link->QueryInterface(IID_PPV_ARGS(&props)))) {
        // PKEY_Title: the task's name in the jump list.
        static const PROPERTYKEY kTitle = {
            {0xF29F85E0, 0x4FF9, 0x1068, {0xAB, 0x91, 0x08, 0x00, 0x2B, 0x27, 0xB3, 0xD9}}, 2};
        const wchar_t* title = L"New window";
        const size_t bytes = (wcslen(title) + 1) * sizeof(wchar_t);
        PROPVARIANT value;
        ::PropVariantInit(&value);
        value.vt = VT_LPWSTR;
        value.pwszVal = static_cast<wchar_t*>(::CoTaskMemAlloc(bytes));
        if (value.pwszVal != nullptr) {
          memcpy(value.pwszVal, title, bytes);
          props->SetValue(kTitle, value);
          props->Commit();
        }
        ::PropVariantClear(&value);
        props->Release();
      }
      tasks->AddObject(link);
      IObjectArray* array = nullptr;
      if (SUCCEEDED(tasks->QueryInterface(IID_PPV_ARGS(&array)))) {
        list->AddUserTasks(array);
        array->Release();
      }
      list->CommitList();
    }
    if (link) link->Release();
    if (tasks) tasks->Release();
    if (removed) removed->Release();
  }
  list->Release();
}
