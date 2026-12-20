#import "GWMLayerMesh.h"
#import <objc/message.h>
// Runtime-only CA mesh ABI, documented by Bartosz Ciechanowski:
// https://ciechanow.ski/mesh-transforms/ . No upstream implementation copied.
typedef struct { CGFloat x,y,z; } GWMPoint3D;
typedef struct { CGPoint from; GWMPoint3D to; } GWMVertex;
typedef struct { unsigned int indices[4]; float weights[4]; } GWMFace;
static SEL factory(void) {
    static SEL sel = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sel = NSSelectorFromString(@"meshTransformWithVertexCount:vertices:faceCount:faces:depthNormalization:");
    });
    return sel;
}
static SEL setMeshTransformSelector(void) {
    static SEL sel = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sel = NSSelectorFromString(@"setMeshTransform:");
    });
    return sel;
}
static SEL subdivisionSelector(void) {
    static SEL sel = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sel = NSSelectorFromString(@"setSubdivisionSteps:");
    });
    return sel;
}
static Class meshTransformClass(void) {
    static Class cls = Nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cls = NSClassFromString(@"CAMeshTransform");
    });
    return cls;
}
BOOL GWMLayerMeshAvailable(void) {
    static BOOL available = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class cls = meshTransformClass();
        available = cls && [cls respondsToSelector:factory()] &&
            [CALayer instancesRespondToSelector:setMeshTransformSelector()];
    });
    return available;
}
id GWMCreateLayerMesh(const CGPoint *from,const CGPoint *to,NSUInteger columns,NSUInteger rows) {
    if (!GWMLayerMeshAvailable() || columns<2 || rows<2 || columns>128 || rows>128) return nil;
    NSUInteger count=columns*rows, facesCount=(columns-1)*(rows-1);
    enum { GWMStackLimit = 600 };
    GWMVertex stackVertices[GWMStackLimit];
    GWMFace stackFaces[GWMStackLimit];
    GWMVertex *vertices = count <= GWMStackLimit ? stackVertices : calloc(count,sizeof(GWMVertex));
    GWMFace *faces = facesCount <= GWMStackLimit ? stackFaces : calloc(facesCount,sizeof(GWMFace));
    if (!vertices || !faces) {
        if (vertices != stackVertices) free(vertices);
        if (faces != stackFaces) free(faces);
        return nil;
    }
    for (NSUInteger i=0;i<count;i++) vertices[i]=(GWMVertex){from[i],{to[i].x,to[i].y,0}};
    for(NSUInteger y=0;y<rows-1;y++) for(NSUInteger x=0;x<columns-1;x++) {
        unsigned int a=(unsigned int)(y*columns+x);
        faces[y*(columns-1)+x]=(GWMFace){{a,a+1,a+(unsigned int)columns+1,a+(unsigned int)columns},{0,0,0,0}};
    }
    id mesh=nil;
    @try {
        id (*make)(id,SEL,NSUInteger,const GWMVertex *,NSUInteger,const GWMFace *,NSString *)=(void *)objc_msgSend;
        mesh=make(meshTransformClass(),factory(),count,vertices,facesCount,faces,@"none");
        // Match the existing triangle mesh; don't smooth/control-point-subdivide it.
        SEL subSel = subdivisionSelector();
        id mutable=[mesh mutableCopy];
        if ([mutable respondsToSelector:subSel]) {
            ((void (*)(id,SEL,NSInteger))objc_msgSend)(mutable,subSel,0);
            mesh=[mutable copy];
        }
    } @catch(NSException *exception) { mesh=nil; }
    if (vertices != stackVertices) free(vertices);
    if (faces != stackFaces) free(faces);
    return mesh;
}
BOOL GWMApplyLayerMesh(CALayer *layer,id mesh) {
    @try { [layer setValue:mesh forKey:@"meshTransform"];return YES; }
    @catch(NSException *exception) { return NO; }
}
BOOL GWMAnimateLayerMesh(CALayer *layer,NSArray *values,NSArray<NSNumber *> *times,CFTimeInterval duration,NSString *key) {
    @try {
        CAKeyframeAnimation *motion=[CAKeyframeAnimation animationWithKeyPath:@"meshTransform"];
        motion.values=values;motion.keyTimes=times;motion.duration=duration;
        motion.calculationMode=kCAAnimationLinear;
        motion.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
        motion.preferredFrameRateRange=CAFrameRateRangeMake(80.0f,120.0f,120.0f);
        [layer addAnimation:motion forKey:key];return YES;
    } @catch(NSException *exception) { return NO; }
}
