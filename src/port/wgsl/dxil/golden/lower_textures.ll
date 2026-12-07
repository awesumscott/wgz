; entry fs (fragment)
%"class.Texture2D<vector<float, 4> >" = type { <4 x float> }
%struct.SamplerState = type { i32 }
%"class.Texture2D<vector<unsigned int, 4> >" = type { <4 x i32> }
%"class.RWTexture2D<unsigned int>" = type { i32 }
%"class.RWTexture2D<vector<float, 4> >" = type { <4 x float> }
%dx.types.Handle = type { i8* }
%dx.types.ResRet.f32 = type { float, float, float, float, i32 }
%dx.types.ResRet.i32 = type { i32, i32, i32, i32, i32 }
%dx.types.Dimensions = type { i32, i32, i32, i32 }

define void @fs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 3, i32 0, i32 2, i1 false)
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 0, i1 false)
  %2 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 1, i32 1, i1 false)
  %3 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 3, i1 false)
  %4 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 1, i32 4, i1 false)
  %5 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %6 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %7 = call %dx.types.ResRet.f32 @dx.op.sample.f32(i32 60, %dx.types.Handle %1, %dx.types.Handle %0, float %5, float %6, float undef, float undef, i32 0, i32 0, i32 undef, float undef)
  %8 = extractvalue %dx.types.ResRet.f32 %7, 0
  %9 = extractvalue %dx.types.ResRet.f32 %7, 1
  %10 = extractvalue %dx.types.ResRet.f32 %7, 2
  %11 = extractvalue %dx.types.ResRet.f32 %7, 3
  %12 = call %dx.types.ResRet.f32 @dx.op.sample.f32(i32 60, %dx.types.Handle %1, %dx.types.Handle %0, float %5, float %6, float undef, float undef, i32 1, i32 -1, i32 undef, float undef)
  %13 = extractvalue %dx.types.ResRet.f32 %12, 0
  %14 = extractvalue %dx.types.ResRet.f32 %12, 1
  %15 = extractvalue %dx.types.ResRet.f32 %12, 2
  %16 = extractvalue %dx.types.ResRet.f32 %12, 3
  %17 = call %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32 62, %dx.types.Handle %1, %dx.types.Handle %0, float %5, float %6, float undef, float undef, i32 0, i32 1, i32 undef, float 2)
  %18 = extractvalue %dx.types.ResRet.f32 %17, 0
  %19 = extractvalue %dx.types.ResRet.f32 %17, 1
  %20 = extractvalue %dx.types.ResRet.f32 %17, 2
  %21 = extractvalue %dx.types.ResRet.f32 %17, 3
  %22 = call %dx.types.ResRet.f32 @dx.op.textureLoad.f32(i32 66, %dx.types.Handle %1, i32 0, i32 1, i32 2, i32 undef, i32 undef, i32 undef, i32 undef)
  %23 = extractvalue %dx.types.ResRet.f32 %22, 0
  %24 = extractvalue %dx.types.ResRet.f32 %22, 1
  %25 = extractvalue %dx.types.ResRet.f32 %22, 2
  %26 = extractvalue %dx.types.ResRet.f32 %22, 3
  %27 = call %dx.types.ResRet.i32 @dx.op.textureLoad.i32(i32 66, %dx.types.Handle %2, i32 1, i32 1, i32 2, i32 undef, i32 undef, i32 undef, i32 undef)
  %28 = extractvalue %dx.types.ResRet.i32 %27, 0
  %29 = extractvalue %dx.types.ResRet.i32 %27, 1
  %30 = extractvalue %dx.types.ResRet.i32 %27, 2
  %31 = extractvalue %dx.types.ResRet.i32 %27, 3
  %32 = call %dx.types.ResRet.i32 @dx.op.textureLoad.i32(i32 66, %dx.types.Handle %4, i32 undef, i32 3, i32 4, i32 undef, i32 undef, i32 undef, i32 undef)
  %33 = extractvalue %dx.types.ResRet.i32 %32, 0
  %34 = call %dx.types.Dimensions @dx.op.getDimensions(i32 72, %dx.types.Handle %1, i32 0)
  %35 = extractvalue %dx.types.Dimensions %34, 0
  %36 = extractvalue %dx.types.Dimensions %34, 1
  %37 = call %dx.types.Dimensions @dx.op.getDimensions(i32 72, %dx.types.Handle %1, i32 1)
  %38 = extractvalue %dx.types.Dimensions %37, 0
  %39 = extractvalue %dx.types.Dimensions %37, 1
  %40 = add i32 %35, %38
  %41 = add i32 %36, %39
  %42 = call %dx.types.Dimensions @dx.op.getDimensions(i32 72, %dx.types.Handle %3, i32 0)
  %43 = extractvalue %dx.types.Dimensions %42, 0
  %44 = extractvalue %dx.types.Dimensions %42, 1
  %45 = add i32 %40, %43
  %46 = add i32 %41, %44
  %47 = fadd float %8, %13
  %48 = fadd float %9, %14
  %49 = fadd float %10, %15
  %50 = fadd float %11, %16
  %51 = fadd float %47, %18
  %52 = fadd float %48, %19
  %53 = fadd float %49, %20
  %54 = fadd float %50, %21
  %55 = fadd float %51, %23
  %56 = fadd float %52, %24
  %57 = fadd float %53, %25
  %58 = fadd float %54, %26
  call void @dx.op.textureStore.f32(i32 67, %dx.types.Handle %3, i32 %45, i32 %46, i32 undef, float %55, float %56, float %57, float %58, i8 15)
  %59 = add i32 %28, %33
  call void @dx.op.textureStore.i32(i32 67, %dx.types.Handle %4, i32 1, i32 1, i32 undef, i32 %59, i32 %59, i32 %59, i32 %59, i8 15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %8)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %9)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %10)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %11)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #1
declare %dx.types.ResRet.f32 @dx.op.sample.f32(i32, %dx.types.Handle, %dx.types.Handle, float, float, float, float, i32, i32, i32, float) #0
declare %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32, %dx.types.Handle, %dx.types.Handle, float, float, float, float, i32, i32, i32, float) #0
declare %dx.types.ResRet.f32 @dx.op.textureLoad.f32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i32) #0
declare %dx.types.ResRet.i32 @dx.op.textureLoad.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i32) #0
declare %dx.types.Dimensions @dx.op.getDimensions(i32, %dx.types.Handle, i32) #0
declare void @dx.op.textureStore.f32(i32, %dx.types.Handle, i32, i32, i32, float, float, float, float, i8) #2
declare void @dx.op.textureStore.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i32, i8) #2
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!34}
!dx.entryPoints = !{!53}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %struct.SamplerState* undef
!10 = !"s"
!11 = i32 2
!12 = !{!1, !9, !10, !1, !11, !0, !1, null}
!13 = %"class.Texture2D<vector<float, 4> >"* undef
!14 = !"t"
!15 = i32 9
!16 = !{!1, !15}
!17 = !{!1, !13, !14, !1, !1, !0, !11, !1, !16}
!18 = %"class.Texture2D<vector<unsigned int, 4> >"* undef
!19 = !"ti"
!20 = i32 5
!21 = !{!1, !20}
!22 = !{!0, !18, !19, !1, !0, !0, !11, !1, !21}
!23 = %"class.RWTexture2D<vector<float, 4> >"* undef
!24 = !"w"
!25 = i32 3
!26 = !{!1, !23, !24, !1, !25, !0, !11, !8, !8, !8, !16}
!27 = %"class.RWTexture2D<unsigned int>"* undef
!28 = !"r"
!29 = i32 4
!30 = !{!0, !27, !28, !1, !29, !0, !11, !8, !8, !8, !21}
!31 = !{!17, !22}
!32 = !{!26, !30}
!33 = !{!12}
!34 = !{!31, !32, null, !33}
!35 = !{!25, !25}
!36 = !"LOC"
!37 = i8 9
!38 = i8 0
!39 = !{!1}
!40 = i8 2
!41 = !{!1, !36, !37, !38, !39, !40, !0, !40, !0, !38, !35}
!42 = !{!41}
!43 = i32 15
!44 = !{!25, !43}
!45 = !"SV_Target"
!46 = i8 16
!47 = i8 4
!48 = !{!1, !45, !37, !46, !39, !38, !0, !47, !1, !38, !44}
!49 = !{!48}
!50 = !{!42, !49, null}
!51 = void ()* @fs
!52 = !"fs"
!53 = !{!51, !52, !50, !34, null}
