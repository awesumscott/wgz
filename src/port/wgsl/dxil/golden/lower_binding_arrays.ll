; entry fs (fragment)
%"class.Texture2D<vector<float, 4> >" = type { <4 x float> }
%struct.SamplerState = type { i32 }
%"class.Texture2D<vector<unsigned int, 4> >" = type { <4 x i32> }
%dx.types.Handle = type { i8* }
%dx.types.ResRet.f32 = type { float, float, float, float, i32 }
%dx.types.Dimensions = type { i32, i32, i32, i32 }
%dx.types.ResRet.i32 = type { i32, i32, i32, i32, i32 }

define void @fs() {
bb0:
  %0 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 1, i32 undef)
  %3 = call i32 @dx.op.binary.i32(i32 40, i32 %0, i32 3)
  %4 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 %3, i1 true)
  %5 = call i32 @dx.op.binary.i32(i32 40, i32 %0, i32 1)
  %6 = add i32 %5, 4
  %7 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 3, i32 0, i32 %6, i1 true)
  %8 = call %dx.types.ResRet.f32 @dx.op.sample.f32(i32 60, %dx.types.Handle %4, %dx.types.Handle %7, float %1, float %2, float undef, float undef, i32 0, i32 0, i32 undef, float undef)
  %9 = extractvalue %dx.types.ResRet.f32 %8, 0
  %10 = extractvalue %dx.types.ResRet.f32 %8, 1
  %11 = extractvalue %dx.types.ResRet.f32 %8, 2
  %12 = extractvalue %dx.types.ResRet.f32 %8, 3
  %13 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 2, i1 false)
  %14 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 3, i32 0, i32 5, i1 false)
  %15 = call %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32 62, %dx.types.Handle %13, %dx.types.Handle %14, float %1, float %2, float undef, float undef, i32 0, i32 0, i32 undef, float 0)
  %16 = extractvalue %dx.types.ResRet.f32 %15, 0
  %17 = extractvalue %dx.types.ResRet.f32 %15, 1
  %18 = extractvalue %dx.types.ResRet.f32 %15, 2
  %19 = extractvalue %dx.types.ResRet.f32 %15, 3
  %20 = call i32 @dx.op.binary.i32(i32 40, i32 %0, i32 3)
  %21 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 %20, i1 true)
  %22 = call %dx.types.Dimensions @dx.op.getDimensions(i32 72, %dx.types.Handle %21, i32 0)
  %23 = extractvalue %dx.types.Dimensions %22, 0
  %24 = extractvalue %dx.types.Dimensions %22, 1
  %25 = call i32 @dx.op.binary.i32(i32 40, i32 %0, i32 2)
  %26 = add i32 %25, 1
  %27 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 1, i32 %26, i1 true)
  %28 = sdiv i32 %23, 2
  %29 = sdiv i32 %24, 2
  %30 = call %dx.types.ResRet.i32 @dx.op.textureLoad.i32(i32 66, %dx.types.Handle %27, i32 0, i32 %28, i32 %29, i32 undef, i32 undef, i32 undef, i32 undef)
  %31 = extractvalue %dx.types.ResRet.i32 %30, 0
  %32 = extractvalue %dx.types.ResRet.i32 %30, 1
  %33 = extractvalue %dx.types.ResRet.i32 %30, 2
  %34 = extractvalue %dx.types.ResRet.i32 %30, 3
  %35 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 1, i32 3, i1 false)
  %36 = call %dx.types.ResRet.i32 @dx.op.textureLoad.i32(i32 66, %dx.types.Handle %35, i32 0, i32 0, i32 0, i32 undef, i32 undef, i32 undef, i32 undef)
  %37 = extractvalue %dx.types.ResRet.i32 %36, 0
  %38 = extractvalue %dx.types.ResRet.i32 %36, 1
  %39 = extractvalue %dx.types.ResRet.i32 %36, 2
  %40 = extractvalue %dx.types.ResRet.i32 %36, 3
  %41 = add i32 %31, %37
  %42 = add i32 %32, %38
  %43 = add i32 %33, %39
  %44 = add i32 %34, %40
  %45 = fadd float %9, %16
  %46 = fadd float %10, %17
  %47 = fadd float %11, %18
  %48 = fadd float %12, %19
  %49 = uitofp i32 %41 to float
  %50 = uitofp i32 %42 to float
  %51 = uitofp i32 %43 to float
  %52 = uitofp i32 %44 to float
  %53 = fadd float %45, %49
  %54 = fadd float %46, %50
  %55 = fadd float %47, %51
  %56 = fadd float %48, %52
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %53)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %54)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %55)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %56)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #1
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare %dx.types.ResRet.f32 @dx.op.sample.f32(i32, %dx.types.Handle, %dx.types.Handle, float, float, float, float, i32, i32, i32, float) #0
declare %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32, %dx.types.Handle, %dx.types.Handle, float, float, float, float, i32, i32, i32, float) #0
declare %dx.types.Dimensions @dx.op.getDimensions(i32, %dx.types.Handle, i32) #0
declare %dx.types.ResRet.i32 @dx.op.textureLoad.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!27}
!dx.entryPoints = !{!51}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = [2 x %struct.SamplerState]* undef
!10 = !"s"
!11 = i32 4
!12 = i32 2
!13 = !{!1, !9, !10, !1, !11, !12, !1, null}
!14 = [4 x %"class.Texture2D<vector<float, 4> >"]* undef
!15 = !"t"
!16 = i32 9
!17 = !{!1, !16}
!18 = !{!1, !14, !15, !1, !1, !11, !12, !1, !17}
!19 = [3 x %"class.Texture2D<vector<unsigned int, 4> >"]* undef
!20 = !"u"
!21 = i32 3
!22 = i32 5
!23 = !{!1, !22}
!24 = !{!0, !19, !20, !0, !0, !21, !12, !1, !23}
!25 = !{!18, !24}
!26 = !{!13}
!27 = !{!25, null, null, !26}
!28 = !{!21, !0}
!29 = !"LOC"
!30 = i8 5
!31 = i8 0
!32 = !{!1}
!33 = i8 1
!34 = !{!1, !29, !30, !31, !32, !33, !0, !33, !0, !31, !28}
!35 = !{!21, !21}
!36 = i8 9
!37 = !{!0}
!38 = i8 2
!39 = !{!0, !29, !36, !31, !37, !38, !0, !38, !12, !31, !35}
!40 = !{!34, !39}
!41 = i32 15
!42 = !{!21, !41}
!43 = !"SV_Target"
!44 = i8 16
!45 = i8 4
!46 = !{!1, !43, !36, !44, !32, !31, !0, !45, !1, !31, !42}
!47 = !{!46}
!48 = !{!40, !47, null}
!49 = void ()* @fs
!50 = !"fs"
!51 = !{!49, !50, !48, !27, null}
