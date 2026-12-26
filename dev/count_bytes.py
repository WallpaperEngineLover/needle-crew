# Adds byte counters (mp.nb) to a COPY of the mod for mp_nettest.gd: python3 dev/count_bytes.py <copy of mods/needle_party>
import re,sys
p=sys.argv[1]+"/mp.gd"; s=open(p,"rb").read().decode().replace("\r\n","\n")
def f(m):
    names=[a.split(':')[0].strip() for a in m.group(2).split(',') if a.strip()] if m.group(2) else []
    return m.group(0)+'\n\t_nb("%s", [%s])'%(m.group(1),', '.join(names))
s,n=re.subn(r'^func (_rx_\w+)\((.*)\) -> void:',f,s,flags=re.M)
s+='''

var nb := {}
func _nb(k: String, a: Array) -> void:
	var e: Array = nb.get_or_add(k, [0, 0])
	e[0] += var_to_bytes(a).size() + 8
	e[1] += 1
'''
open(p,'w').write(s); print(n,'instrumented')
