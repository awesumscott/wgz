; entry cs (compute)
@sum = external addrspace(3) global i32, align 4
@w = external addrspace(3) global [4 x i32], align 4

define void @cs() {
bb0:
  %0 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %1 = icmp eq i32 %0, 0
  br i1 %1, label bb1, label bb2
bb1:
  store i32 0, i32 addrspace(3)* @sum, align 4
  br label bb2
bb2:
  %2 = icmp ult i32 %0, 4
  br i1 %2, label bb3, label bb4
bb3:
  %3 = call i32 @dx.op.binary.i32(i32 40, i32 %0, i32 3)
  %4 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 %3
  store i32 0, i32 addrspace(3)* %4, align 4
  br label bb4
bb4:
  call void @dx.op.barrier(i32 80, i32 9)
  %5 = urem i32 %0, 4
  %6 = call i32 @dx.op.binary.i32(i32 40, i32 %5, i32 3)
  %7 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 %6
  %8 = load i32, i32 addrspace(3)* %7, align 4
  %9 = urem i32 %0, 4
  %10 = call i32 @dx.op.binary.i32(i32 40, i32 %9, i32 3)
  %11 = add i32 %0, 1
  %12 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 %10
  store i32 %11, i32 addrspace(3)* %12, align 4
  %13 = load i32, i32 addrspace(3)* @sum, align 4
  %14 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 3
  %15 = load i32, i32 addrspace(3)* %14, align 4
  %16 = add i32 %13, %15
  store i32 %16, i32 addrspace(3)* @sum, align 4
  %17 = load i32, i32 addrspace(3)* @sum, align 4
  %18 = add i32 %8, %17
  %19 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 3
  %20 = load i32, i32 addrspace(3)* %19, align 4
  %21 = sub i32 %18, %20
  %22 = add i32 %21, 1
  %23 = call i32 @dx.op.binary.i32(i32 40, i32 %0, i32 3)
  %24 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 %23
  %25 = load i32, i32 addrspace(3)* %24, align 4
  %26 = add i32 %22, %25
  ret void
}

declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #0
declare void @dx.op.barrier(i32, i32) #1

attributes #0 = { nounwind readnone }
attributes #1 = { noduplicate nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!12}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 4
!9 = !{!8, !0, !0}
!10 = !{!8, !9}
!11 = void ()* @cs
!12 = !{!11, !5, null, null, !10}
