#include "strix-index.h"
#include <cassert>
#include <cstdio>
#include <fcntl.h>
#include <sys/stat.h>

int main() {
    wchar_t temp[MAX_PATH], name[MAX_PATH];
    assert(GetTempPathW(MAX_PATH, temp));
    assert(GetTempFileNameW(temp, L"idx", 0, name));
    int fd = _wopen(name, _O_BINARY | _O_RDWR);
    assert(fd >= 0 && _write(fd, "abcd", 4) == 4);
    _close(fd);
    fd = _wopen(name, _O_BINARY | _O_RDONLY);
    uint64_t hash = 0;
    std::wstring path;
    FILETIME stamp{};
    {
        strix::index_entry a, b;
        if (!a.init(fd, 0, 4, temp)) {
            printf("Index unavailable, NTFS with a readable USN required, error %lu\n", GetLastError());
            _close(fd);
            DeleteFileW(name);
            return 2;
        }
        path = a.path;
        assert(GetFileTime(a.lock.get(), nullptr, nullptr, &stamp));
        assert(!b.init(fd, 2, 4, temp));
        assert(a.save(42) && a.read(hash) && hash == 42);
        assert(b.init(fd, 0, 3, temp) && !b.read(hash));
        assert(_wopen(name, _O_WRONLY) < 0);
        FILE * f = _wfopen(path.c_str(), L"r+b");
        assert(f && fseek(f, offsetof(strix::index_entry::record, hash), SEEK_SET) == 0);
        assert(fputc(77, f) != EOF && fclose(f) == 0);
        assert(!a.read(hash));
        assert(a.save(42));
        f = _wfopen(path.c_str(), L"wb");
        assert(f && fclose(f) == 0 && !a.read(hash) && a.save(42));
    }
    _close(fd);
    fd = _wopen(name, _O_BINARY | _O_WRONLY);
    assert(fd >= 0 && _write(fd, "wxyz", 4) == 4);
    assert(SetFileTime(reinterpret_cast<HANDLE>(_get_osfhandle(fd)), nullptr, nullptr, &stamp));
    _close(fd);
    fd = _wopen(name, _O_BINARY | _O_RDONLY);
    {
        strix::index_entry next;
        assert(next.init(fd, 0, 4, temp) && !next.read(hash));
    }
    _close(fd);
    assert(DeleteFileW(name) && DeleteFileW(path.c_str()));
    puts("Index round-trip, file lock, bounds, corruption and stale-file tests passed.");
}
