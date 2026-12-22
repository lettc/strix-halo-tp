#include "strix-stream.h"
#include <vector>
#include <fstream>
#include <cstdio>
int main(){
    wchar_t dir[MAX_PATH],path[MAX_PATH];
    DWORD size_dir=GetTempPathW(MAX_PATH,dir);
    if(!size_dir||size_dir>=MAX_PATH)return 7;
    const size_t MB=1u<<20;
    DWORD h1,h2;
    GetProcessHandleCount(GetCurrentProcess(),&h1);
    for(size_t size : {4096ull,8ull*MB,32ull*MB,32ull*MB+4096,97ull*MB+8192}) {
        if(!GetTempFileNameW(dir,L"stx",0,path))return 8;
        std::vector<uint8_t> input(size);
        for (size_t k=0;k<size;k++) input[k]=(uint8_t)((k^(k>>9)^(k>>22))%251);
        std::ofstream f(path,std::ios::binary);
        f.write((char*)input.data(),size); f.close();
        if(!f)return 1;
        bool ok=true; size_t total=0;
        auto cb=[&](const void *data,size_t offset,size_t len){
            ok=ok&&offset==total&&offset+len<=size&&!memcmp(input.data()+offset,data,len);
            total+=len;
        };
        if(strix::stream_file(path,size+4096,cb)||strix::stream_file(path,size-1,cb)||total) return 2;
        if(!strix::stream_file(path,size,cb)||!ok||total!=size)return 3;
        printf("%zu bytes correct\n",size);
        if(_wremove(path)!=0)return 4;
        if(strix::stream_file(path,size,cb))return 5;
    }
    GetProcessHandleCount(GetCurrentProcess(),&h2);
    printf("handles before/after: %lu/%lu\n",h1,h2);
    return h2>h1+2?6:0;
}
