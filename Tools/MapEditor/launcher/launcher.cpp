#include <windows.h>
#include <string>
#include <vector>

static bool FileExistsW(const std::wstring& p) {
    DWORD attr = GetFileAttributesW(p.c_str());
    return (attr != INVALID_FILE_ATTRIBUTES) && !(attr & FILE_ATTRIBUTE_DIRECTORY);
}

static std::wstring FindPythonW() {
    // 1. Search PATH for pythonw.exe
    wchar_t buf[MAX_PATH * 4]{};
    if (SearchPathW(nullptr, L"pythonw.exe", nullptr, MAX_PATH * 4, buf, nullptr) > 0) {
        return std::wstring(buf);
    }
    // 2. Fallback to common per-user Python installs
    wchar_t localApp[MAX_PATH]{};
    if (GetEnvironmentVariableW(L"LOCALAPPDATA", localApp, MAX_PATH) > 0) {
        const wchar_t* vers[] = {L"Python314", L"Python313", L"Python312", L"Python311"};
        for (const wchar_t* v : vers) {
            std::wstring cand = std::wstring(localApp) + L"\\Programs\\Python\\" + v + L"\\pythonw.exe";
            if (FileExistsW(cand)) return cand;
        }
    }
    // 3. Fallback to pyw.exe launcher
    if (SearchPathW(nullptr, L"pyw.exe", nullptr, MAX_PATH * 4, buf, nullptr) > 0) {
        return std::wstring(buf);
    }
    return L"";
}

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR lpCmdLine, int) {
    wchar_t exePath[MAX_PATH * 4]{};
    GetModuleFileNameW(nullptr, exePath, MAX_PATH * 4);
    std::wstring exeDir(exePath);
    size_t slash = exeDir.find_last_of(L"\\/");
    if (slash != std::wstring::npos) {
        exeDir.resize(slash);
    }

    std::wstring scriptPath = exeDir + L"\\desktop_app.py";
    if (!FileExistsW(scriptPath)) {
        MessageBoxW(
            nullptr,
            (L"找不到主程式：\n" + scriptPath).c_str(),
            L"Shiori 視覺化路網編輯器",
            MB_OK | MB_ICONERROR
        );
        return 1;
    }

    std::wstring pyw = FindPythonW();
    if (pyw.empty()) {
        MessageBoxW(
            nullptr,
            L"找不到 pythonw.exe，請確認系統已安裝 Python 3.11+ 與 pywebview。",
            L"Shiori 視覺化路網編輯器",
            MB_OK | MB_ICONERROR
        );
        return 2;
    }

    std::wstring cmd = L"\"" + pyw + L"\" \"" + scriptPath + L"\"";
    if (lpCmdLine && lpCmdLine[0] != L'\0') {
        cmd += L" ";
        cmd += lpCmdLine;
    }

    STARTUPINFOW si{};
    si.cb = sizeof(si);
    PROCESS_INFORMATION pi{};
    std::vector<wchar_t> cmdBuf(cmd.begin(), cmd.end());
    cmdBuf.push_back(L'\0');

    BOOL ok = CreateProcessW(
        nullptr,
        cmdBuf.data(),
        nullptr,
        nullptr,
        FALSE,
        CREATE_NO_WINDOW,
        nullptr,
        exeDir.c_str(),
        &si,
        &pi
    );

    if (!ok) {
        MessageBoxW(
            nullptr,
            L"無法啟動 Shiori 視覺化路網編輯器（CreateProcess 失敗）。",
            L"Shiori 視覺化路網編輯器",
            MB_OK | MB_ICONERROR
        );
        return 3;
    }

    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    return 0;
}
