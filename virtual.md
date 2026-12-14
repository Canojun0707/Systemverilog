
---



`virtual`은 문맥에 따라 뜻이 달라지는 키워드로, 네 가지 형태로 쓰인다.

| 형태 | 붙는 위치 | 의미 |
|---|---|---|
| `virtual function` / `virtual task` | 클래스 메서드 | 실제 객체 타입 기준으로 호출 (다형성) |
| `virtual class` | 클래스 선언 | 인스턴스화할 수 없는 추상 클래스 |
| `pure virtual` | 추상 클래스의 메서드 | 본체 없는 선언, 자식이 구현해야 함 |
| `virtual interface` | 변수 선언 | interface 인스턴스를 가리키는 핸들 |

---

## 1. virtual method

**문법**

```systemverilog
virtual function <반환타입> <이름>(<인자>);
virtual task <이름>(<인자>);
```

**예시**

```systemverilog
class Base;
  virtual function void print();
    $display("Base");
  endfunction
endclass

class Child extends Base;
  function void print();      // 오버라이드 (virtual 생략 가능)
    $display("Child");
  endfunction
endclass

module tb;
  initial begin
    Base  b;
    Child c = new();
    b = c;
    b.print();                // "Child" (virtual이 없으면 "Base")
  end
endmodule
```

- 부모에서 한 번 `virtual`로 선언하면 자식에서도 계속 virtual이다.
- 오버라이드할 때 반환 타입과 인자 구성이 부모와 같아야 한다.

---

## 2. virtual class (추상 클래스)

**문법**

```systemverilog
virtual class <이름>;
  ...
endclass
```

**예시**

```systemverilog
virtual class Packet;
  int id;
  function void show();
    $display("id=%0d", id);
  endfunction
endclass

class EthPacket extends Packet;
endclass

module tb;
  initial begin
    // Packet p = new();      // 에러: 추상 클래스는 생성할 수 없음
    EthPacket e = new();      // 상속한 클래스는 생성 가능
    e.id = 3;
    e.show();
  end
endmodule
```

---

## 3. pure virtual method

**문법**

```systemverilog
pure virtual function <반환타입> <이름>(<인자>);
pure virtual task <이름>(<인자>);
```

본체와 `endfunction`/`endtask`가 없다. `virtual class`(또는 `interface class`) 안에서만 쓸 수 있다.

**예시**

```systemverilog
virtual class Shape;
  pure virtual function real area();
endclass

class Rect extends Shape;
  real w, h;
  function new(real w, real h);
    this.w = w;
    this.h = h;
  endfunction

  virtual function real area();   // 반드시 구현
    return w * h;
  endfunction
endclass

module tb;
  initial begin
    Shape s;
    Rect  r = new(2.0, 3.0);
    s = r;
    $display("area=%0.1f", s.area());   // area=6.0
  end
endmodule
```

---

## 4. virtual interface

**문법**

```systemverilog
virtual <interface이름> <변수명>;
virtual <interface이름>.<modport이름> <변수명>;
```

클래스는 동적 객체라서 정적인 interface 인스턴스를 포트로 연결할 수 없다. 대신 인스턴스를 가리키는 핸들을 변수로 가진다.

**예시**

```systemverilog
interface bus_if(input logic clk);
  logic       valid;
  logic [7:0] data;
endinterface

class Driver;
  virtual bus_if vif;

  function new(virtual bus_if vif);
    this.vif = vif;
  endfunction

  task send(logic [7:0] d);
    @(posedge vif.clk);
    vif.valid <= 1'b1;
    vif.data  <= d;
    @(posedge vif.clk);
    vif.valid <= 1'b0;
  endtask
endclass

module tb;
  logic clk = 0;
  always #5 clk = ~clk;

  bus_if u_if(clk);           // 실제 interface 인스턴스

  initial begin
    Driver drv = new(u_if);   // 핸들로 전달
    drv.send(8'hAA);
    $finish;
  end
endmodule
```

UVM에서는 보통 `uvm_config_db`로 전달한다.

```systemverilog
// top
uvm_config_db#(virtual bus_if)::set(null, "*", "vif", u_if);

// driver의 build_phase
if (!uvm_config_db#(virtual bus_if)::get(this, "", "vif", vif))
  `uvm_fatal("NOVIF", "vif not set")
```

---

## 참고

UVM의 virtual sequence와 virtual sequencer는 키워드가 아니다. 여러 sequencer를 조율하는 상위 sequence를 부르는 관용적 이름이다.