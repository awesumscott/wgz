; entry cs (compute)
@w = external addrspace(3) global [4 x i32], align 4
@sum = external addrspace(3) global i32, align 4

define void @cs() {
bb0:
  %0 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %1 = icmp eq i32 %0, 0
  br i1 %1, label bb1, label bb2
bb1:
  %2 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 0
  store i32 0, i32 addrspace(3)* %2, align 4
  %3 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 1
  store i32 0, i32 addrspace(3)* %3, align 4
  %4 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 2
  store i32 0, i32 addrspace(3)* %4, align 4
  %5 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 3
  store i32 0, i32 addrspace(3)* %5, align 4
  store i32 0, i32 addrspace(3)* @sum, align 4
  br label bb2
bb2:
  call void @dx.op.barrier(i32 80, i32 9)
  %6 = urem i32 %0, 4
  %7 = call i32 @dx.op.binary.i32(i32 40, i32 %6, i32 3)
  %8 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 %7
  %9 = load i32, i32 addrspace(3)* %8, align 4
  %10 = urem i32 %0, 4
  %11 = call i32 @dx.op.binary.i32(i32 40, i32 %10, i32 3)
  %12 = add i32 %0, 1
  %13 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 %11
  store i32 %12, i32 addrspace(3)* %13, align 4
  %14 = load i32, i32 addrspace(3)* @sum, align 4
  %15 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 3
  %16 = load i32, i32 addrspace(3)* %15, align 4
  %17 = add i32 %14, %16
  store i32 %17, i32 addrspace(3)* @sum, align 4
  %18 = load i32, i32 addrspace(3)* @sum, align 4
  %19 = add i32 %9, %18
  %20 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 3
  %21 = load i32, i32 addrspace(3)* %20, align 4
  %22 = sub i32 %19, %21
  %23 = add i32 %22, 1
  %24 = call i32 @dx.op.binary.i32(i32 40, i32 %0, i32 3)
  %25 = getelementptr [4 x i32], [4 x i32] addrspace(3)* @w, i32 0, i32 %24
  %26 = load i32, i32 addrspace(3)* %25, align 4
  %27 = add i32 %23, %26
  ret void
}

declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #0
declare void @dx.op.barrier(i32, i32) #1
declare i32 @dx.op.binary.i32(i32, i32, i32) #0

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
