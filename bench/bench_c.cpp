// The same files with expat, libxml2 and pugixml. In an environment with
// cxx-compiler, expat, libexpat, libxml2-devel and pugixml:
//   clang++ -O3 -std=c++17 bench_c.cpp -I$CONDA_PREFIX/include -I$CONDA_PREFIX/include/libxml2 \
//     -L$CONDA_PREFIX/lib -Wl,-rpath,$CONDA_PREFIX/lib -lexpat -lxml2 -lpugixml -o bench_c
#include <expat.h>
#include <libxml/parser.h>
#include <libxml/xmlreader.h>
#include <pugixml.hpp>
#include <chrono>
#include <cstdio>
#include <fstream>
#include <iterator>
#include <string>
#include <functional>
#include <algorithm>
#include <vector>
using C=std::chrono::steady_clock;
static size_t cnt; 
static void S(void*,const XML_Char*n,const XML_Char**a){cnt+=n[0];while(*a){cnt+=a[1][0];a+=2;}}
static void E_(void*,const XML_Char*){cnt++;}
static void T(void*,const XML_Char*,int n){cnt+=n;}
void run(const char*lib,const char*f,size_t n,std::function<void()> g){
 int it=1; for(;;){auto a=C::now();for(int i=0;i<it;i++)g();double s=std::chrono::duration<double>(C::now()-a).count(); if(s>.1)break; it*=2;}
 std::vector<double> v; for(int r=0;r<9;r++){auto a=C::now();for(int i=0;i<it;i++)g();v.push_back(std::chrono::duration<double>(C::now()-a).count()/it);} std::sort(v.begin(),v.end());
 printf("%s\t%s\t%.1f\t%.3f\n",f,lib,n/v[4]/1e6,v[4]*1e6);}
int main(int c,char**v){ for(int i=1;i<c;i++){std::ifstream in(v[i],std::ios::binary);std::string s((std::istreambuf_iterator<char>(in)),{});
 run("expat events",v[i],s.size(),[&]{XML_Parser p=XML_ParserCreate(0);XML_SetElementHandler(p,S,E_);XML_SetCharacterDataHandler(p,T);if(!XML_Parse(p,s.data(),s.size(),1))abort();XML_ParserFree(p);});
 run("libxml2 reader",v[i],s.size(),[&]{xmlTextReaderPtr r=xmlReaderForMemory(s.data(),s.size(),0,0,XML_PARSE_HUGE);while(xmlTextReaderRead(r)==1)cnt+=xmlTextReaderNodeType(r);xmlFreeTextReader(r);});
 run("libxml2 tree",v[i],s.size(),[&]{xmlDocPtr d=xmlReadMemory(s.data(),s.size(),0,0,XML_PARSE_HUGE);if(!d)abort();xmlFreeDoc(d);});
 run("pugixml tree",v[i],s.size(),[&]{pugi::xml_document d;if(!d.load_buffer(s.data(),s.size()))abort();cnt+=(size_t)d.first_child().name()[0];});
 } fprintf(stderr,"%zu\n",cnt);}
