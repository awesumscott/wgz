; entry main (compute)
%"class.Texture2D<vector<float, 4> >" = type { <4 x float> }
%struct.SamplerState = type { i32 }
%struct.RWByteAddressBuffer = type { i32 }
%cbuffer.u = type { [1 x <4 x i32>] }
%struct.ByteAddressBuffer = type { i32 }
%"class.RWTexture2D<vector<float, 4> >" = type { <4 x float> }
%dx.types.Handle = type { i8* }
%dx.types.ResBind = type { i32, i32, i32, i8 }
%dx.types.ResourceProperties = type { i32, i32 }
%dx.types.ResRet.f32 = type { float, float, float, float, i32 }
%dx.types.CBufRet.f32 = type { float, float, float, float }
%dx.types.ResRet.i32 = type { i32, i32, i32, i32, i32 }

@w = external addrspace(3) global i64, align 8

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandleFromBinding(i32 217, %dx.types.ResBind [i32 0, i32 0, i32 0, i8 2], i32 0, i1 false)
  %1 = call %dx.types.Handle @dx.op.annotateHandle(i32 216, %dx.types.Handle %0, %dx.types.ResourceProperties [i32 13, i32 16])
  %2 = call %dx.types.Handle @dx.op.createHandleFromBinding(i32 217, %dx.types.ResBind [i32 3, i32 3, i32 0, i8 3], i32 3, i1 false)
  %3 = call %dx.types.Handle @dx.op.annotateHandle(i32 216, %dx.types.Handle %2, %dx.types.ResourceProperties [i32 14, i32 0])
  %4 = call %dx.types.Handle @dx.op.createHandleFromBinding(i32 217, %dx.types.ResBind [i32 2, i32 2, i32 0, i8 0], i32 2, i1 false)
  %5 = call %dx.types.Handle @dx.op.annotateHandle(i32 216, %dx.types.Handle %4, %dx.types.ResourceProperties [i32 2, i32 1033])
  %6 = call %dx.types.Handle @dx.op.createHandleFromBinding(i32 217, %dx.types.ResBind [i32 7, i32 7, i32 0, i8 0], i32 7, i1 false)
  %7 = call %dx.types.Handle @dx.op.annotateHandle(i32 216, %dx.types.Handle %6, %dx.types.ResourceProperties [i32 11, i32 0])
  %8 = call %dx.types.Handle @dx.op.createHandleFromBinding(i32 217, %dx.types.ResBind [i32 1, i32 1, i32 0, i8 1], i32 1, i1 false)
  %9 = call %dx.types.Handle @dx.op.annotateHandle(i32 216, %dx.types.Handle %8, %dx.types.ResourceProperties [i32 4107, i32 0])
  %10 = call %dx.types.Handle @dx.op.createHandleFromBinding(i32 217, %dx.types.ResBind [i32 4, i32 4, i32 0, i8 1], i32 4, i1 false)
  %11 = call %dx.types.Handle @dx.op.annotateHandle(i32 216, %dx.types.Handle %10, %dx.types.ResourceProperties [i32 4098, i32 1033])
  %12 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %13 = icmp eq i32 %12, 0
  br i1 %13, label bb1, label bb2
bb1:
  %14 = atomicrmw xchg i64 addrspace(3)* @w, i64 0 seq_cst
  br label bb2
bb2:
  call void @dx.op.barrier(i32 80, i32 9)
  %15 = atomicrmw add i64 addrspace(3)* @w, i64 1 seq_cst
  %16 = call %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32 62, %dx.types.Handle %5, %dx.types.Handle %3, float 0.5, float 0.5, float undef, float undef, i32 0, i32 0, i32 undef, float 0)
  %17 = extractvalue %dx.types.ResRet.f32 %16, 0
  %18 = extractvalue %dx.types.ResRet.f32 %16, 1
  %19 = extractvalue %dx.types.ResRet.f32 %16, 2
  %20 = extractvalue %dx.types.ResRet.f32 %16, 3
  %21 = urem i32 %12, 2
  %22 = call i32 @dx.op.binary.i32(i32 40, i32 %21, i32 1)
  %23 = add i32 %22, 5
  %24 = call %dx.types.Handle @dx.op.createHandleFromBinding(i32 217, %dx.types.ResBind [i32 5, i32 6, i32 0, i8 0], i32 %23, i1 true)
  %25 = call %dx.types.Handle @dx.op.annotateHandle(i32 216, %dx.types.Handle %24, %dx.types.ResourceProperties [i32 2, i32 1033])
  %26 = call %dx.types.ResRet.f32 @dx.op.textureLoad.f32(i32 66, %dx.types.Handle %25, i32 0, i32 0, i32 0, i32 undef, i32 undef, i32 undef, i32 undef)
  %27 = extractvalue %dx.types.ResRet.f32 %26, 0
  %28 = extractvalue %dx.types.ResRet.f32 %26, 1
  %29 = extractvalue %dx.types.ResRet.f32 %26, 2
  %30 = extractvalue %dx.types.ResRet.f32 %26, 3
  %31 = fadd float %17, %27
  %32 = fadd float %18, %28
  %33 = fadd float %19, %29
  %34 = fadd float %20, %30
  %35 = fmul float %31, 100
  %36 = fcmp oeq float %35, %35
  %37 = select i1 %36, float %35, float 0
  %38 = call float @dx.op.binary.f32(i32 35, float %37, float 0)
  %39 = call float @dx.op.binary.f32(i32 36, float %38, float 18446743000000000000)
  %40 = fptoui float %39 to i64
  %41 = fcmp oge float %37, 18446744000000000000
  %42 = select i1 %41, i64 -1, i64 %40
  %43 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %1, i32 0)
  %44 = extractvalue %dx.types.CBufRet.f32 %43, 0
  %45 = fcmp oeq float %44, %44
  %46 = select i1 %45, float %44, float 0
  %47 = call float @dx.op.binary.f32(i32 35, float %46, float 0)
  %48 = call float @dx.op.binary.f32(i32 36, float %47, float 18446743000000000000)
  %49 = fptoui float %48 to i64
  %50 = fcmp oge float %46, 18446744000000000000
  %51 = select i1 %50, i64 -1, i64 %49
  %52 = add i64 %42, %51
  %53 = mul i32 %12, 4
  %54 = call %dx.types.ResRet.i32 @dx.op.bufferLoad.i32(i32 68, %dx.types.Handle %7, i32 %53, i32 undef)
  %55 = extractvalue %dx.types.ResRet.i32 %54, 0
  %56 = zext i32 %55 to i64
  %57 = add i64 %52, %56
  %58 = call i64 @dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %9, i32 0, i32 0, i32 undef, i32 undef, i64 %57)
  call void @dx.op.textureStore.f32(i32 67, %dx.types.Handle %11, i32 0, i32 0, i32 undef, float %31, float %32, float %33, float %34, i8 15)
  ret void
}

declare %dx.types.Handle @dx.op.createHandleFromBinding(i32, %dx.types.ResBind, i32, i1) #0
declare %dx.types.Handle @dx.op.annotateHandle(i32, %dx.types.Handle, %dx.types.ResourceProperties) #0
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #0
declare void @dx.op.barrier(i32, i32) #1
declare %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32, %dx.types.Handle, %dx.types.Handle, float, float, float, float, i32, i32, i32, float) #2
declare i32 @dx.op.binary.i32(i32, i32, i32) #0
declare %dx.types.ResRet.f32 @dx.op.textureLoad.f32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i32) #2
declare float @dx.op.binary.f32(i32, float, float) #0
declare %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32, %dx.types.Handle, i32) #2
declare %dx.types.ResRet.i32 @dx.op.bufferLoad.i32(i32, %dx.types.Handle, i32, i32) #2
declare i64 @dx.op.atomicBinOp.i64(i32, %dx.types.Handle, i32, i32, i32, i32, i64) #3
declare void @dx.op.textureStore.f32(i32, %dx.types.Handle, i32, i32, i32, float, float, float, float, i8) #3

attributes #0 = { nounwind readnone }
attributes #1 = { noduplicate nounwind }
attributes #2 = { nounwind readonly }
attributes #3 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!6}
!dx.resources = !{!43}
!dx.entryPoints = !{!49}
!0 = i32 1
!1 = i32 6
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = !{!5, !1, !1}
!7 = i1 false
!8 = i32 0
!9 = %cbuffer.u* undef
!10 = !"u"
!11 = i32 16
!12 = !{!8, !9, !10, !8, !8, !0, !11, null}
!13 = %struct.SamplerState* undef
!14 = !"s"
!15 = i32 3
!16 = !{!8, !13, !14, !8, !15, !0, !8, null}
!17 = %"class.Texture2D<vector<float, 4> >"* undef
!18 = !"t"
!19 = i32 2
!20 = i32 9
!21 = !{!8, !20}
!22 = !{!8, !17, !18, !8, !19, !0, !19, !8, !21}
!23 = [2 x %"class.Texture2D<vector<float, 4> >"]* undef
!24 = !"ts"
!25 = i32 5
!26 = !{!0, !23, !24, !8, !25, !19, !19, !8, !21}
!27 = %struct.ByteAddressBuffer* undef
!28 = !"readable"
!29 = i32 7
!30 = i32 11
!31 = !{!19, !27, !28, !8, !29, !0, !30, !8, null}
!32 = %struct.RWByteAddressBuffer* undef
!33 = !"counter"
!34 = !{!8, !32, !33, !8, !0, !0, !30, !7, !7, !7, null}
!35 = %"class.RWTexture2D<vector<float, 4> >"* undef
!36 = !"out"
!37 = i32 4
!38 = !{!0, !35, !36, !8, !37, !0, !19, !7, !7, !7, !21}
!39 = !{!22, !26, !31}
!40 = !{!34, !38}
!41 = !{!12}
!42 = !{!16}
!43 = !{!39, !40, !41, !42}
!44 = i64 269484048
!45 = !{!19, !0, !0}
!46 = !{!8, !44, !37, !45}
!47 = void ()* @main
!48 = !"main"
!49 = !{!47, !48, null, !43, !46}
