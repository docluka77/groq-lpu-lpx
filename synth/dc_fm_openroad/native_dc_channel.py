"""Fail closed if DC drops the LPU-to-PCS channels on the eight-chip parent."""
from pathlib import Path
import re
import sys

def require(condition, why):
    if not condition:
        raise ValueError(why)


def instances(text, module, name):
    regex = (r'^\s*'+module+r'\s+\\gen_chip\[([0-7])\]\.'+name+
             r'\s+\((.*?)\)\s*;')
    entries = re.findall(regex,text,re.M|re.S)
    require(len(entries)==8 and len(dict(entries))==8,'missing '+module)
    result = {}
    for index,body in entries:
        pins = re.findall(r'\.(\w+)\s*\(([^()]*)\)', body)
        require(len(dict(pins))==len(pins) and
                not re.sub(r'\.(\w+)\s*\(([^()]*)\)', '', body).strip(' \t\r\n,'),'invalid '+name)
        result[index] = {pin:re.sub(r'\s+', '', expr).strip('{}').split(',')
                         for pin,expr in pins}
    return result


def audit(text):
    lpu = instances(text, 'groq_native_lpu_link','u_lpu')
    pcs = instances(text, r'groq_c2c_serdes_pcs_\w+','u_pcs')
    live = set()
    for i in sorted(lpu):
        for port,width in [('c2c_tx_valid_o',1),('c2c_tx_data_o',128),
                           ('c2c_tx_timestamp_o',16),('c2c_tx_crc8_o',8),
                           ('c2c_tx_dst_chip_o',4),('c2c_tx_port_sel_o',2),
                           ('cluster_readback_data_o',128),('cluster_readback_valid_o',1),
                           ('cluster_sink_valid_o',1)]:
            bits=lpu[i].get(port,[])
            if port=='c2c_tx_dst_chip_o':
                # Native Dragonfly uses only dst[2:0] for the eight chips.
                require(len(bits)==4 and re.fullmatch(r'SYNOPSYS_UNCONNECTED__\d+',bits[0]),
                        f'LPU {i} unexpected unused destination MSB')
                bits=bits[1:]
                width=3
                require(bits==[f'\\lpu_tx_dst[{i}][{b}]' for b in (2,1,0)],f'LPU {i} destination')
            require(len(bits)==width and all(bit and "'" not in bit and
                    'UNCONNECTED' not in bit for bit in bits),f'LPU {i} missing or tied {port}')
            require(len(set(bits))==width and not live.intersection(bits),f'aliased {i} {port}')
            live.update(bits)
        for port,src in [('tx_flit_valid_i','c2c_tx_valid_o'),('tx_flit_data_i','c2c_tx_data_o')]:
            require(pcs[i].get(port)==lpu[i][src],f'PCS {i} bad connection {port}')
        require(pcs[i].get('tx_opcode_i')==lpu[i]['c2c_tx_crc8_o'][-4:],f'PCS {i} opcode')
        require(pcs[i].get('tx_hop_cnt_i',[])[-2:]==lpu[i]['c2c_tx_port_sel_o'],f'PCS {i} hops')
        require(pcs[i]['tx_hop_cnt_i'][:2]==["1'b0"]*2 and len(pcs[i]['tx_hop_cnt_i'])==4,
                f'PCS {i} hop prefix')
        require(pcs[i].get('tx_dst_chip_i')==["1'b0"]+
                [f'\\cluster_routed_dst_o[{i}][{b}]' for b in (2,1,0)],f'PCS {i} routed destination')
        for name,width in [('ts',64),('crc8',32)]:
            pattern=rf'^\s+FD2\s+\\gen_chip\[{i}\]\.{name}_replay_flat_q_reg\[(\d+)\]\s+\('
            bits=sorted(map(int,re.findall(pattern,text,re.M)))
            require(bits==list(range(width)),f'chip {i} missing {name} replay register')
    return len(live)


if __name__=='__main__':
    print('AUDITED_LPU_CHANNEL_BITS',audit(Path(sys.argv[1]).read_text()))
