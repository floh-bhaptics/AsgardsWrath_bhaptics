/* game_thread.dll: tells the mod if it is running in the game's main thread.
 *
 * UE4SS 3.0.1 runs ExecuteInGameThread() callbacks at the next ProcessEvent call, and
 * Unreal also makes those calls in its worker threads, e.g. for animations. Using game
 * objects there can crash the game.
 *
 * Build in a "x64 Native Tools Command Prompt for VS":
 *   cl /O2 /GS- /LD game_thread.c /link /NODEFAULTLIB /ENTRY:DllMain kernel32.lib /OUT:..\lib\game_thread.dll
 */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <tlhelp32.h>

static DWORD gameThread = 0;

/* The first thread of the process: Unreal uses it as the game thread */
static DWORD OldestThread(void)
{
    DWORD oldest = 0, process = GetCurrentProcessId();
    ULONGLONG oldestTime = ~0ULL;
    THREADENTRY32 entry;
    HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
    if (snapshot == INVALID_HANDLE_VALUE) return 0;
    entry.dwSize = sizeof(entry);
    if (Thread32First(snapshot, &entry)) {
        do {
            HANDLE thread;
            FILETIME created, exited, kernel, user;
            if (entry.th32OwnerProcessID != process) continue;
            thread = OpenThread(THREAD_QUERY_LIMITED_INFORMATION, FALSE, entry.th32ThreadID);
            if (thread == NULL) continue;
            if (GetThreadTimes(thread, &created, &exited, &kernel, &user)) {
                ULONGLONG time = ((ULONGLONG)created.dwHighDateTime << 32) | created.dwLowDateTime;
                if (time < oldestTime) {
                    oldestTime = time;
                    oldest = entry.th32ThreadID;
                }
            }
            CloseHandle(thread);
        } while (Thread32Next(snapshot, &entry));
    }
    CloseHandle(snapshot);
    return oldest;
}

/* A Lua function that doesn't need the Lua library: the return value is the number of
 * results, which are taken from the top of the stack. So is_game_thread(true) returns
 * true in the game thread, and nothing in any other one. */
__declspec(dllexport) int is_game_thread(void *L)
{
    (void)L;
    if (gameThread == 0) gameThread = OldestThread();
    return GetCurrentThreadId() == gameThread ? 1 : 0;
}

BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, LPVOID reserved)
{
    (void)instance; (void)reason; (void)reserved;
    return TRUE;
}
