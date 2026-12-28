"""Exercise parent-channel checks on a freshly exported Dragonfly gate file."""
from pathlib import Path
import sys,re
from native_dc_channel import audit


def test(path):
    text=path.read_text()
    if audit(text)!=2304:
        raise ValueError('wrong active pin count')
    cases=[
        ('zero_valid', 'tx_flit_valid_i', "1'b0"),
        ('wrong_chip', 'tx_flit_valid_i', 'cluster_c2c_tx_valid_o[1]'),
        ('tied_payload', 'tx_flit_data_i', "{128'b0}"),
        ('lost_readback', 'cluster_readback_valid_o', ''),
        ('live_dst_open', 'c2c_tx_dst_chip_o', '{SYNOPSYS_UNCONNECTED__1,SYNOPSYS_UNCONNECTED__2,b,c}'),
        ('bad_hops', 'tx_hop_cnt_i', "{4'b0000}"),
        ('bad_opcode', 'tx_opcode_i', "{4'b0000}"),
        ('routed_dst', 'tx_dst_chip_i', "{4'b0000}")]
    def rejected(label,mutant):
        if text==mutant:
            raise ValueError('mutation not applied: '+label)
        try:
            audit(mutant)
        except ValueError as exc:
            print('REJECTED',label,str(exc))
            return
        raise ValueError('mutation survived: '+label)
    for label,pin,expr in cases:
        pattern=r'\.'+pin+r'\([^()]*\)'
        mutant=re.sub(pattern,lambda m:'.'+pin+'('+expr+')',text,count=1)
        rejected(label,mutant)
    for pin in ('ts','crc8'):
        key=r'\gen_chip[0].'+pin+'_replay_flat_q_reg[0]'
        rejected('lost_'+pin,text.replace(key,'renamed_replay',1))


if __name__=='__main__':
    test(Path(sys.argv[1]))
