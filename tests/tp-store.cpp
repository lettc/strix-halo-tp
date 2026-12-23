// Windows NTFS test. No RPC connection or GPU. Model two unequal row segments.
#include <cassert>
#include <cstdio>
#include <sys/stat.h>
#include <vector>
#include <cstring>
struct ggml_tensor {
    size_t bytes;
    int type = 0;
    void * buffer = nullptr;
    void * view_src = nullptr;
};
static size_t ggml_nbytes(ggml_tensor * t) { return t->bytes; }
static bool ggml_is_contiguous(ggml_tensor *) { return true; }
static void * ggml_backend_buffer_get_type(void * p) { return p; }
static void * ggml_backend_buft_get_device(void * p) { return p; }
static void * ggml_backend_dev_backend_reg(void * p) { return p; }
static void * ggml_backend_reg_get_proc_address(void *,const char *) { return nullptr; }
static std::vector<unsigned char> local, remote;
static void ggml_backend_tensor_set(ggml_tensor * t,const void * p,size_t at,size_t bytes) {
    assert(t->bytes==local.size() && at+bytes<=local.size());
    std::memcpy(local.data()+at,p,bytes);
}
#include "tp-cache.h"

static bool pull(ggml_tensor * t,const void * data,size_t size,uint64_t * id) {
    assert(t->bytes==size);
    if (data) {
        remote.resize(size);
        std::memcpy(remote.data(),data,size);
        *id=37;
    }
    return *id==37 && remote.size()==size;
}
int main() {
    wchar_t dir[MAX_PATH], file[MAX_PATH];
    assert(GetTempPathW(MAX_PATH,dir) && GetTempFileNameW(dir,L"tpw",0,file));
    constexpr size_t rows=3072, left=4096, right=5120;
    std::vector<unsigned char> source(rows*(left+right));
    for (size_t i=0;i<source.size();++i) source[i]=(unsigned char)((i*17+i/413)%251);
    int fd=_wopen(file,_O_WRONLY|_O_BINARY);
    assert(fd>=0 && _write(fd,source.data(),(unsigned)source.size())==(int)source.size());
    _close(fd);
    fd=_wopen(file,_O_RDONLY|_O_BINARY);
    assert(fd>=0);
    ggml_tensor a{rows*left}, b{rows*right};
    local.resize(a.bytes);
    const std::wstring bin=std::wstring(file)+L".shard",idx=bin+L".entry";
    auto bind=[&](strix::tp_entry & e){
        e.idx=idx;e.bin=bin;e.probe=pull;
        e.ranks[0]=&a;e.ranks[1]=&b;
        e.sizes[0]=a.bytes;e.sizes[1]=b.bytes;
        e.layout[0]=left;e.layout[1]=right;e.layout[2]=left+right;
        std::memcpy(e.rec.widths,e.layout,sizeof(e.layout));
        assert(e.original.init(fd,0,source.size(),dir));
        e.rec.source=e.original.identity;
        e.rec.format=2;
    };
    {
        strix::tp_entry e;bind(e);bool saved=false;
        assert(!e.restore() && e.create(source.data(),saved) && saved);
    }
    std::fill(local.begin(),local.end(),0);
    {
        strix::tp_entry e;bind(e);
        assert(e.restore());
        for(size_t i=0;i<rows;++i) {
            const auto * p=source.data()+i*(left+right);
            assert(!std::memcmp(p,local.data()+i*left,left));
            assert(!std::memcmp(p+left,remote.data()+i*right,right));
        }
    }
    {
        strix::tp_entry e;bind(e);++e.rec.widths[0];assert(!e.restore());
        --e.rec.widths[0];++e.rec.source.usn;assert(!e.restore());
    }
    {
        strix::tp_entry e;bind(e);
        remote.clear(); assert(!e.restore());
    }
    {
        const int out=_wopen(bin.c_str(),_O_WRONLY|_O_BINARY|_O_TRUNC);
        assert(out>=0);_close(out);
        strix::tp_entry e;bind(e);
        remote.resize(b.bytes);assert(!e.restore());
    }
    _close(fd);
    assert(DeleteFileW(bin.c_str()) && DeleteFileW(idx.c_str()) && DeleteFileW(file));
    puts("TP row packing, local reload and invalidation tests passed");
}
