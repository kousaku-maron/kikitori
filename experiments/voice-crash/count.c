// Counts the ways into E5RT. DYLD_INSERT_LIBRARIES=count.dylib <program>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
typedef uint64_t w;
#define WAY(name) extern w name(w,w,w,w,w,w,w,w); static atomic_long n_##name; \
  static w my_##name(w a,w b,w c,w d,w e,w f,w g,w h){ atomic_fetch_add(&n_##name,1); return name(a,b,c,d,e,f,g,h);} \
  __attribute__((used,section("__DATA,__interpose"))) static struct {const void*r;const void*o;} i_##name={(const void*)my_##name,(const void*)name};
WAY(e5rt_execution_stream_submit_async)
WAY(e5rt_execution_stream_execute_sync)
WAY(e5rt_execution_stream_encode_operation)
__attribute__((destructor)) static void end(void){ fprintf(stderr,"async %ld sync %ld encoded %ld\n",n_e5rt_execution_stream_submit_async,n_e5rt_execution_stream_execute_sync,n_e5rt_execution_stream_encode_operation); }
