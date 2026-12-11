"""Offline descriptor/geometry experiments, never app acceptance evidence.
OpenCV/NumPy optional research dependencies; Android reprocessing is authoritative.
"""
import argparse
import json
import math
from pathlib import Path
import cv2
import numpy as np


def rotation(q):
    w,x,y,z=np.asarray(q)/np.linalg.norm(q)
    return np.array([[1-2*(y*y+z*z),2*(x*y-z*w),2*(x*z+y*w)],
                     [2*(x*y+z*w),1-2*(x*x+z*z),2*(y*z-x*w)],
                     [2*(x*z-y*w),2*(y*z+x*w),1-2*(x*x+y*y)]])


def angle(r):
    return float(np.degrees(np.arccos(np.clip((np.trace(r)-1)/2,-1,1))))


def rays(points,k,basis):
    rays=np.c_[((points[:,0]-k[2])/k[0]),((points[:,1]-k[3])/k[1]),np.ones(len(points))]@basis.T
    return rays/np.linalg.norm(rays,axis=1)[:,None]


def fit(a,b):
    u,_,vt=np.linalg.svd(a.T@b)
    r=vt.T@u.T
    if np.linalg.det(r)<0:
        vt[-1]*=-1;r=vt.T@u.T
    return r


def validate(pa,pb,k,basis,prior,seed):
    result={'matches':len(pa)}
    if len(pa)<16:return result|{'result':'too_few_matches'}
    a,b=rays(pa,k,basis),rays(pb,k,basis)
    rng=np.random.default_rng(seed);best=[]
    for _ in range(240):
        ids=rng.choice(len(a),3,replace=False);r=fit(a[ids],b[ids])
        ids=np.flatnonzero(np.sum((a@r.T)*b,axis=1)>=math.cos(math.radians(2)))
        if len(ids)>len(best):best=ids
    if len(best)<12:return result|{'result':'rotation_estimation_failed','inliers':len(best)}
    r=fit(a[best],b[best]);div=angle(prior.T@r)
    cells=lambda p:len(set(map(tuple,(p[best]/[320,240]).astype(int))))
    result|={'inliers':len(best),'visualRotationDegrees':angle(r),'inertialDivergenceDegrees':div,
             'sourceCells':cells(pa),'targetCells':cells(pb)}
    result['result']=('low_inlier_ratio' if len(best)<len(pa)*.45 else 'inertial_divergence' if div>8 else
                      'poor_spatial_distribution' if min(cells(pa),cells(pb))<4 else 'offline_geometric_candidate')
    return result


def matches(a,b,mask_a=None,mask_b=None):
    orb=cv2.ORB_create(1200,scaleFactor=1.2,nlevels=16)
    ka,da=orb.detectAndCompute(a,mask_a);kb,db=orb.detectAndCompute(b,mask_b)
    if da is None or db is None or len(db)<2:return np.empty((0,2)),np.empty((0,2))
    pairs=[p[0] for p in cv2.BFMatcher(cv2.NORM_HAMMING).knnMatch(da,db,k=2) if len(p)==2 and p[0].distance<.76*p[1].distance]
    used=set();unique=[]
    for m in sorted(pairs,key=lambda m:m.distance):
        if m.trainIdx not in used:unique.append(m);used.add(m.trainIdx)
    return np.asarray([ka[m.queryIdx].pt for m in unique]).reshape(-1,2),np.asarray([kb[m.trainIdx].pt for m in unique]).reshape(-1,2)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('session',type=Path);parser.add_argument('--cross-ring',action='store_true')
    args=parser.parse_args();s=args.session
    report=json.load(open(s/'pose_graph_report.json'));poses=report['poses'];manifest=json.load(open(s/'session.json'))
    k=np.array(json.load(open(s/'camera_calibration_report.json'))['videoCalibration']['videoIntrinsics'])*np.array([1280/3264,720/1836,1280/3264,720/1836])
    theta=math.radians(-manifest['profile']['sensorOrientation']);rz=np.array([[math.cos(theta),-math.sin(theta),0],[math.sin(theta),math.cos(theta),0],[0,0,1]])
    basis=rz@np.diag([1,-1,-1]);K=np.array([[k[0],0,k[2]],[0,k[1],k[3]],[0,0,1]])
    pairs=[(i,i+1) for i in [417,428,1011,1370,1451,1467]]
    if args.cross_ring:
        rings=manifest['targetPitches'];node_ring=[];heading=[]
        for p in poses:
            f=rotation(p['quaternion'])@np.array([0,0,-1]);pitch=np.degrees(np.arcsin(np.clip(f[2],-1,1)))
            node_ring.append(int(np.argmin(np.abs(np.array(rings)-pitch))));heading.append(math.atan2(f[0],f[1]))
        # Reproduce production landmark spacing; choose nearest adjacent-ring headings
        # from different baseline components, plus the three accepted cross-ring edges.
        parent=list(range(len(poses)))
        def root(i):
            while parent[i]!=i:i=parent[i]
            return i
        for e in report['edgeDiagnostics']:parent[root(e['to'])]=root(e['from'])
        landmarks=[0]
        for i in range(1,len(poses)):
            j=landmarks[-1];dot=np.dot(rotation(poses[i]['quaternion'])[:,2],rotation(poses[j]['quaternion'])[:,2])
            if poses[i]['ptsUs']-poses[j]['ptsUs']>=900000 and (dot<math.cos(math.radians(10)) or node_ring[i]!=node_ring[j]):landmarks.append(i)
        ranked=sorted(range(len(rings)),key=lambda i:rings[i]);candidates=[]
        for a in landmarks:
            for b in landmarks:
                if b<=a or abs(ranked.index(node_ring[a])-ranked.index(node_ring[b]))!=1 or root(a)==root(b):continue
                delta=abs(math.atan2(math.sin(heading[a]-heading[b]),math.cos(heading[a]-heading[b])))
                candidates.append((delta,a,b))
        pairs=[(e['from'],e['to']) for e in report['edgeDiagnostics'] if e['kind']=='cross_ring_orb']+[(a,b) for _,a,b in sorted(candidates)[:24]]
    needed=sorted({i for pair in pairs for i in pair});images={};capture=cv2.VideoCapture(str(s/'capture.mp4'))
    for i in needed:
        capture.set(cv2.CAP_PROP_POS_MSEC,poses[i]['ptsUs']/1000);ok,image=capture.read()
        if not ok:raise ValueError(f'Cannot decode node {i}')
        images[i]=cv2.cvtColor(cv2.resize(image,(1280,720)),cv2.COLOR_BGR2GRAY)
    capture.release();output=[]
    for a,b in pairs:
        prior=rotation(poses[b]['quaternion']).T@rotation(poses[a]['quaternion']);H=K@basis.T@prior@basis@np.linalg.inv(K)
        def mask(h):return cv2.erode(cv2.warpPerspective(np.full((720,1280),255,np.uint8),h,(1280,720)),np.ones((17,17),np.uint8))
        modes={'full':(images[a],images[b],None,None),
               'projected_overlap':(images[a],images[b],mask(np.linalg.inv(H)),mask(H)),
               'prealigned_overlap':(cv2.warpPerspective(images[a],H,(1280,720)),images[b],mask(H),mask(H))}
        results={}
        for name,(ia,ib,ma,mb) in modes.items():
            pa,pb=matches(ia,ib,ma,mb)
            if name=='prealigned_overlap' and len(pa):pa=cv2.perspectiveTransform(pa.astype(np.float64)[None],np.linalg.inv(H))[0]
            results[name]=validate(pa,pb,k,basis,prior,a*1009+b)
        output.append({'from':a,'to':b,'results':results})
    print(json.dumps({'opencv':cv2.__version__,'note':'Offline SVD/RANSAC experiment, not Android acceptance. Frames selected by approximate seek.', 'pairs':output},indent=2))


if __name__=='__main__':main()
