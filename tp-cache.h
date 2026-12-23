#pragma once
#ifdef _WIN32
#include "strix-index.h"
#include "../ggml/src/ggml-rpc/strix-stream.h"
#include <fcntl.h>
#include <future>
#include <io.h>
#include <vector>
#include <string>
#include <cstring>
#include <algorithm>

extern "C" __declspec(dllimport) bool strix_tp_layout(const ggml_tensor *,ggml_tensor **,size_t *);
namespace strix {
// The row widths and stride completely describe the two contiguous rank slices.
// Do not use these records for interleaved segments, tied views or activations.
struct tp_entry {
    using probe_fn=bool (*)(ggml_tensor *,const void *,size_t,uint64_t *);
    probe_fn probe=nullptr;
    ggml_tensor * ranks[2]={};
    size_t layout[3]={};
    size_t sizes[2]={};
    index_entry original,local;
    struct manifest {
        index_entry::key source,shard;
        uint64_t format, widths[3], type, peer_key;
        unsigned char digest[32];
    } rec{};
    std::wstring bin,idx;
    static bool sum(const manifest & r,unsigned char * hash){
        return BCryptHash(BCRYPT_SHA256_ALG_HANDLE,nullptr,0,
            (PUCHAR)&r,offsetof(manifest,digest),hash,32)>=0;
    }
    bool eligible(ggml_tensor * t,int fd,uint64_t off,size_t bytes,const wchar_t * path){
        if(!path || !*path || bytes<(1u<<20) || bytes>(2ull<<30) || !t->buffer ||
            t->view_src || !ggml_is_contiguous(t) || !strix_tp_layout(t,ranks,layout))return false;
        for(int j=0;j<2;++j){
            sizes[j]=ggml_nbytes(ranks[j]);
            if(!sizes[j] || sizes[j]>(1200ull<<20))return false;
        }
        if(sizes[1]<(512u<<10) || !original.init(fd,off,bytes,path))return false;
        auto dev=ggml_backend_buft_get_device(ggml_backend_buffer_get_type(ranks[1]->buffer));
        auto reg=dev?ggml_backend_dev_backend_reg(dev):nullptr;
        if(!reg)return false;
        probe=reinterpret_cast<probe_fn>(ggml_backend_reg_get_proc_address(reg,"strix_rpc_weight_v1"));
        if(!probe)return false;
        rec.source=original.identity;
        rec.format=2;
        rec.type=t->type;
        for(int j=0;j<3;++j)rec.widths[j]=layout[j];
        const auto root=original.path+L"-tp2-"+std::to_wstring(layout[0])+L"-"+std::to_wstring(layout[1]);
        bin=root+L".part";idx=root+L".entry";
        return true;
    }
    bool stamp(index_entry & e) const {
        int fd=_wopen(bin.c_str(),_O_RDONLY|_O_BINARY|_O_NOINHERIT);
        if(fd<0)return false;
        bool ok=e.init(fd,0,sizes[0],L"") && e.identity.length==sizes[0];
        _close(fd);
        return ok;
    }
    bool restore(){
        scoped_handle in(CreateFileW(idx.c_str(),GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_DELETE,nullptr,
                                      OPEN_EXISTING,FILE_ATTRIBUTE_NORMAL,nullptr));
        manifest disk{};
        unsigned char digest[32];
        DWORD got=0;
        LARGE_INTEGER len{};
        if(in.get()==INVALID_HANDLE_VALUE || !GetFileSizeEx(in.get(),&len) || len.QuadPart!=sizeof(disk) ||
            !ReadFile(in.get(),&disk,sizeof(disk),&got,nullptr) || got!=sizeof(disk) ||
            !sum(disk,digest) || memcmp(digest,disk.digest,32) ||
            memcmp(&rec.source,&disk.source,sizeof(rec.source)) || rec.format!=disk.format ||
            rec.type!=disk.type || memcmp(rec.widths,disk.widths,sizeof(rec.widths)) ||
            !stamp(local) || memcmp(&local.identity,&disk.shard,sizeof(disk.shard)))return false;
        uint64_t hash=disk.peer_key;
        auto pull=std::async(std::launch::async,[this,hash]() mutable {
            return probe(ranks[1],nullptr,sizes[1],&hash);
        });
        bool ok=stream_file(bin.c_str(),sizes[0],[this](const void * data,size_t offset,size_t len){
            ggml_backend_tensor_set(ranks[0],data,offset,len);
        });
        if(!ok){
            scoped_handle f(CreateFileW(bin.c_str(),GENERIC_READ,FILE_SHARE_READ,nullptr,OPEN_EXISTING,FILE_FLAG_SEQUENTIAL_SCAN,nullptr));
            if(f.get()!=INVALID_HANDLE_VALUE){
                std::vector<uint8_t> buf(8u<<20);
                size_t pos=0;
                while(pos<sizes[0]){
                    const DWORD n=(DWORD)std::min(buf.size(),sizes[0]-pos);
                    DWORD nr=0;
                    if(!ReadFile(f.get(),buf.data(),n,&nr,nullptr) || n!=nr)break;
                    ggml_backend_tensor_set(ranks[0],buf.data(),pos,n);
                    pos+=n;
                }
                ok=pos==sizes[0];
            }
        }
        const bool hit=pull.get();
        if(!ok || !hit)local.lock.reset();
        return hit && ok;
    }
    bool write_one(const std::wstring & name,const void * data,DWORD n){
        const auto temp=name+L".tmp-"+std::to_wstring(GetCurrentProcessId())+L"-"+std::to_wstring(GetCurrentThreadId());
        scoped_handle file(CreateFileW(temp.c_str(),GENERIC_WRITE,0,nullptr,CREATE_NEW,FILE_ATTRIBUTE_NORMAL,nullptr));
        if(file.get()==INVALID_HANDLE_VALUE)return false;
        DWORD nw=0;
        bool ok=WriteFile(file.get(),data,n,&nw,nullptr) && n==nw;
        file.reset();
        if(ok && MoveFileExW(temp.c_str(),name.c_str(),MOVEFILE_REPLACE_EXISTING))return true;
        DeleteFileW(temp.c_str());
        return false;
    }
    const uint8_t * pack(const uint8_t * src,int j,std::vector<uint8_t> & buf){
        if(layout[j]==layout[2])return src;
        const auto width=layout[j];
        const size_t offset=j?layout[0]:0;
        if(width==sizes[j])return src+offset;
        buf.resize(sizes[j]);
        for(size_t i=0;i<sizes[j]/width;++i)
            std::memcpy(buf.data()+i*width,src+i*layout[2]+offset,width);
        return buf.data();
    }
    bool create(const uint8_t * src,bool & saved){
        saved=false;
        auto worker=std::async(std::launch::async,[this,src](){
            std::vector<uint8_t> b;
            auto p=pack(src,1,b);
            return probe(ranks[1],p,sizes[1],&rec.peer_key);
        });
        std::vector<uint8_t> b;
        const auto p=pack(src,0,b);
        ggml_backend_tensor_set(ranks[0],p,0,sizes[0]);
        const bool ok=write_one(bin,p,(DWORD)sizes[0]);
        if(!worker.get())return false;
        if(ok && stamp(local)){
            rec.shard=local.identity;
            saved=sum(rec,rec.digest) && write_one(idx,&rec,sizeof(rec));
        }
        return true;
    }
};
}
#endif
