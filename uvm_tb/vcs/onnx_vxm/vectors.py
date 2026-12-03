"""Run ONNX backend fixtures and seeded graphs against the VXM instruction contract."""
import json
import os
import sys
from pathlib import Path
import numpy as np
import onnx
from onnx import helper, numpy_helper
from onnx.reference import ReferenceEvaluator

sys.path.insert(0,str(Path(__file__).resolve().parents[3]/"compiler"))
from groq_deterministic_compiler import RtlBitExactHelper


def evaluator(op, count, **attrs):
    names = ["arg%d" % i for i in range(count)]
    node = helper.make_node(op,names,["result"],**attrs)
    return ReferenceEvaluator(node,opsets={"":18})


OPS = {op:evaluator(op,2) for op in ("Add","Sub","Mul","Max","Min")}
OPS.update({op:evaluator(op,1,keepdims=1) for op in ("ReduceSum","ReduceMax")})
OPS.update(Relu=evaluator("Relu",1),Clip=evaluator("Clip",3),QuantizeLinear=evaluator("QuantizeLinear",3))
FIXTURES = {"test_add_uint8":1,"test_sub_uint8":10,"test_mul_uint8":2,"test_quantizelinear":9}


def apply(op,*args):
    return OPS[op].run(None,{"arg%d"%i:np.asarray(x) for i,x in enumerate(args)})[0]


def pack(values,width):
    return sum((int(v)&((1<<width)-1))<<(width*i) for i,v in enumerate(values))


def row(op,shift,a,b,c,bias,wide,y):
    return (op,shift,pack(a,8),pack(b,8),pack(c,8),pack(bias,32),pack(wide,32),pack(y,8))


def fixtures():
    root=Path(onnx.__file__).parent/"backend/test/data/node"
    for name,op in FIXTURES.items():
        folder=root/name
        model=onnx.load(str(folder/"model.onnx"))
        data=folder/"test_data_set_0"
        reads=lambda f: numpy_helper.to_array(onnx.load_tensor(str(f)))
        inputs=[reads(f) for f in sorted(data.glob("input_*.pb"))]
        expected=reads(data/"output_0.pb")
        actual=ReferenceEvaluator(model).run(None,dict(zip((i.name for i in model.graph.input),inputs)))[0]
        np.testing.assert_array_equal(actual,expected)
        a=inputs[0].astype(np.int32).ravel()
        quant=op==9
        b=np.zeros_like(a) if quant else inputs[1].astype(np.int32).ravel()
        if quant:
            assert float(inputs[1])==2.0 and int(inputs[2])==128
        y=expected.astype(np.int32).ravel()-(128 if quant else 0)
        assert np.all((y>=-128)&(y<=127))
        for offset in range(0,len(a),16):
            def chunk(v):
                part=v[offset:offset+16]
                return np.pad(part,(0,16-len(part)))
            x,z,w=chunk(a),chunk(b),chunk(y)
            zero=np.zeros(16,dtype=np.int32)
            yield row(op,int(quant),zero if quant else x,z,zero,x if quant else zero,x if quant else w,w)


def activation_vectors(seed):
    # Only rsqrt/exp follow the compiler's native discrete table contract.
    tables = quantized_activations()
    for op,fn in [(6,RtlBitExactHelper.rsqrt_lut_int8),(7,RtlBitExactHelper.exp_lut_int8)]:
        tables[op] = np.array([fn(x) for x in range(-128,128)], dtype=np.int32)
    gather = evaluator("Gather",2)
    zero = np.zeros(16,dtype=np.int32)
    for op in (4,5,6,7,8):
        for i in range(4096 if op==8 else 16):
            key = ((i*16+np.arange(16,dtype=np.int32))*40503+seed)%65536
            a = key//256-128 if op==8 else key%256-128
            b = key%256-128
            act = gather.run(None,dict(arg0=tables[4 if op==8 else op],arg1=(a+128).astype(np.int64)))[0]
            full = np.floor_divide(apply("Mul",act,b),64) if op==8 else act
            yield row(op,0,a,b,zero,zero,full,apply("Clip",full,np.int32(-128),np.int32(127)))


def quantized_activations():
    # Characterize the two Q1.6 nonlinear tables independently of their native encoding.
    x = np.arange(-128,128,dtype=np.float64)/64
    sigmoid = evaluator("Sigmoid",1).run(None,dict(arg0=x))[0]
    erf = evaluator("Erf",1).run(None,dict(arg0=x/np.sqrt(2.0)))[0]
    gelu = apply("Mul",0.5*x,apply("Add",np.ones_like(x),erf))
    return {4:np.rint(64*x*sigmoid).astype(np.int32), 5:np.rint(64*gelu).astype(np.int32)}


def activation_errors():
    ideal_codes = quantized_activations()
    stats = {}
    for name,fn,ideal in (("SiLU",RtlBitExactHelper.silu_lut_int8,ideal_codes[4]),
                         ("GELU",RtlBitExactHelper.gelu_lut_int8,ideal_codes[5])):
        native = np.array([fn(i) for i in range(-128,128)])
        error = np.abs(native-ideal)
        stats[name] = dict(peak_codes=int(error.max()), mean_abs_codes=float(error.mean()))
    if any(s["peak_codes"] for s in stats.values()):
        raise ValueError("compiler nonlinear encoding differs from ONNX: %r" % stats)
    return stats


def vectors(seed):
    yield from fixtures()
    yield from activation_vectors(seed)
    rng=np.random.default_rng(seed)
    names={1:"Add",10:"Sub",2:"Mul",11:"Max",12:"Min",13:"Relu",14:"ReduceSum",15:"ReduceMax"}
    lo,hi=np.int32(-128),np.int32(127)
    for i in range(256):
        a,b,c=rng.integers(-128,128,(3,16),dtype=np.int32)
        bias=rng.integers(-65536,65536,16,dtype=np.int32)
        shift=i%8
        for op in (1,10,2,3,11,12,13,14,15,9):
            if op==9:
                full=bias
                y=apply("QuantizeLinear",bias.astype(np.float32),np.float32(2**shift),np.int8(0))
            else:
                if op==3:
                    full=apply("Add",apply("Mul",a,b),bias)
                elif op in (13,14,15):
                    full=np.broadcast_to(apply(names[op],a),(16,))
                else:
                    full=apply(names[op],a,b)
                y=apply("Clip",full,lo,hi)
            yield row(op,shift,a,b,c,bias,full,y)


if __name__=="__main__":
    build=Path(sys.argv[1])
    seed=int(os.environ.get("OPLIB_SEED","40517"))
    for i in range(2):
        with (build/("onnx%d.txt"%i)).open("w") as out:
            for values in vectors(seed+i):
                print(*(format(v,"x") for v in values),file=out)
    (build/"oracle.json").write_text(json.dumps(dict(onnx=onnx.__version__,seeds=[seed,seed+1],
        fixtures=list(FIXTURES),opset=18,activation_error=activation_errors()),indent=2))
