"""Writes the files the benchmarks read into the current directory."""

import random
random.seed(7); r=random
hx=lambda n:''.join(r.choice('0123456789abcdef') for _ in range(n))
# S3 ListObjectsV2, 1000 keys, compact
s='<?xml version="1.0" encoding="UTF-8"?>\n<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><Name>lake</Name><Prefix/><KeyCount>1000</KeyCount><MaxKeys>1000</MaxKeys><IsTruncated>false</IsTruncated>'
for i in range(1000): s+=f'<Contents><Key>warehouse/db/table/data/year=2026/month={i%12+1}/part-{i:05d}-{hx(32)}.parquet</Key><LastModified>2026-12-28T0{i%10}:00:00.000Z</LastModified><ETag>&quot;{hx(32)}&quot;</ETag><Size>{r.randrange(10**8)}</Size><StorageClass>STANDARD</StorageClass></Contents>'
open('s3-list.xml','w').write(s+'</ListBucketResult>')
# EC2 DescribeInstances, indented
s='<?xml version="1.0" encoding="UTF-8"?>\n<DescribeInstancesResponse xmlns="http://ec2.amazonaws.com/doc/2016-11-15/">\n    <reservationSet>\n'
for i in range(400):
    s+=f'        <item>\n            <reservationId>r-{hx(17)}</reservationId>\n            <instancesSet>\n                <item>\n                    <instanceId>i-{hx(17)}</instanceId>\n                    <instanceState>\n                        <code>16</code>\n                        <name>running</name>\n                    </instanceState>\n                    <instanceType>m7g.large</instanceType>\n                    <placement>\n                        <availabilityZone>us-east-2a</availabilityZone>\n                        <tenancy>default</tenancy>\n                    </placement>\n                    <tagSet>\n                        <item>\n                            <key>Name</key>\n                            <value>worker-{i}</value>\n                        </item>\n                    </tagSet>\n                </item>\n            </instancesSet>\n        </item>\n'
open('ec2.xml','w').write(s+'    </reservationSet>\n</DescribeInstancesResponse>\n')
# OSM: attributes
s='<?xml version="1.0"?>\n<osm version="0.6">\n'
for i in range(8000): s+=f' <node id="{r.randrange(10**9)}" lat="{r.uniform(-90,90):.7f}" lon="{r.uniform(-180,180):.7f}" version="{r.randrange(9)}" timestamp="2026-01-0{r.randrange(1,9)}T00:00:00Z" user="mapper{i%97}">\n  <tag k="highway" v="crossing"/>\n </node>\n'
open('osm.xml','w').write(s+'</osm>\n')
# prose
w='the of a parser reads text and writes it back when asked for some reason nobody remembers now'.split()
s='<article>'
for i in range(1500): s+='<p>'+' '.join(r.choice(w) for _ in range(150))+(' &amp; so on' if i%3==0 else '')+'</p>\n'
open('prose.xml','w').write(s+'</article>')
s='<article>'
for i in range(1500): s+='<p>'+''.join(chr(r.randrange(0x4e00,0x9fa5)) for _ in range(200))+'</p>\n'
open('chinese.xml','w',encoding='utf8').write(s+'</article>')
open('small.xml','w').write('<?xml version="1.0" encoding="UTF-8"?>\n<Error><Code>NoSuchKey</Code><Message>The specified key does not exist.</Message><Key>a/b/c</Key><RequestId>4442587FB7D0A2F9</RequestId></Error>')
